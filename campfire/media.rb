require "digest"
require "json"
require "securerandom"
require "vips"
require_relative "jobs/preview_queue"
require_relative "store/files"

module Campfire
  # Image inspection and variant generation over libvips. Blocks untrusted loaders
  # and caps dimensions before decoding pixels.
  module Media
    extend self

    Vips.block_untrusted(true)
    Vips.block("VipsForeignLoadOpenslide", true)

    IMAGE_TYPES = %w[image/png image/jpeg image/gif image/webp].freeze
    PREVIEWABLE_TYPES = %w[video/mp4 video/quicktime video/webm application/pdf].freeze
    SAFE_INLINE_TYPES = (IMAGE_TYPES + PREVIEWABLE_TYPES + %w[audio/mpeg audio/mp4 audio/ogg audio/wav audio/flac]).freeze
    MAX_PIXELS = 250_000_000
    MAX_DIMENSION = 65_535

    VariantSpec = Struct.new(:name, :width, :height, :ext, :content_type, :digest)

    def spec(name, width, height, ext)
      VariantSpec.new(name, width, height, ext, "image/#{ext}", Digest::SHA256.base64digest("resize_to_limit:#{width}x#{height}:#{ext}"))
    end

    VARIANTS = {
      thumb: spec(:thumb, 1200, 800, "webp"), avatar: spec(:avatar, 512, 512, "webp"),
      logo: spec(:logo, 512, 512, "png"), small_logo: spec(:small_logo, 192, 192, "png")
    }.freeze

    def image_type?(content_type) = IMAGE_TYPES.include?(content_type)
    def previewable?(content_type) = PREVIEWABLE_TYPES.include?(content_type)
    def inline_allowed?(content_type) = SAFE_INLINE_TYPES.include?(content_type)
    def thumb_digest = VARIANTS.fetch(:thumb).digest

    def dimensions_allowed?(width, height)
      width > 0 && height > 0 && width <= MAX_DIMENSION && height <= MAX_DIMENSION && width * height <= MAX_PIXELS
    end

    # Reads image dimensions lazily from the header without decoding pixels.
    def analyze(path, content_type)
      return {"identified" => true} unless image_type?(content_type)

      image = Vips::Image.new_from_file(path)
      width = image.width
      height = image.height
      return {"identified" => true, "analyzed" => false, "preview" => false} unless width > 0 && height > 0

      meta = {"identified" => true, "analyzed" => true, "width" => width, "height" => height}
      meta["preview"] = false unless dimensions_allowed?(width, height)
      meta
    rescue Vips::Error
      {"identified" => true, "analyzed" => false, "preview" => false}
    end

    # Returns the cached variant blob, generating and storing it on demand if allowed.
    def variant(blob, name)
      spec = VARIANTS.fetch(name)
      existing = Store::Files.find_variant_blob(blob.id, spec.digest)
      return existing if Store::Files.on_disk?(existing)
      return nil if (name == :thumb && blob.metadata["preview"] == false) || !resizable?(blob)

      resize(blob, spec)
    end

    # Generates the message thumbnail on upload; queues a job for videos and PDFs.
    def prepare_thumbnail(blob)
      type = blob.content_type
      return nil if previewable?(type) && (Jobs::PreviewQueue.enqueue(blob.id) || true)
      return nil unless image_type?(type) && blob.metadata["preview"] != false

      thumb = variant(blob, :thumb)
      note_thumbnail(blob, thumb)
      thumb
    end

    def turned?(original, thumb)
      (original["width"].to_i <=> original["height"].to_i) * (thumb["width"].to_i <=> thumb["height"].to_i) < 0
    end

    def variant_filename(filename, ext)
      stem = filename.sub(/\.[^.]+\z/, "")
      "#{stem.empty? ? "image" : stem}.#{ext}"
    end

    private

    def resizable?(blob)
      return false unless image_type?(blob.content_type) && Store::Files.on_disk?(blob)

      meta = blob.metadata
      width = meta["width"].to_i
      height = meta["height"].to_i
      width <= 0 || height <= 0 || dimensions_allowed?(width, height)
    end

    def resize(blob, spec)
      image = Vips::Image.new_from_file("#{blob.path}[fail-on=error]")
      return nil unless dimensions_allowed?(image.width, image.height)

      resized = image.thumbnail_image(spec.width, height: spec.height, size: :down)
      Store.make_directory(Store::Files.root)
      path = File.join(Store::Files.root, "tmp_#{SecureRandom.hex(8)}.#{spec.ext}")
      resized.write_to_file(path)
      store_resized(blob, spec, path, resized)
    rescue Vips::Error
      nil
    ensure
      Store::Files.delete_file(path) if path
    end

    def store_resized(blob, spec, path, image)
      meta = {"identified" => true, "analyzed" => true, "width" => image.width, "height" => image.height}
      staged = Store::Files.stage_path(path, filename: variant_filename(blob.filename, spec.ext), content_type: spec.content_type)
      Store::Files.store_variant(blob.id, spec.digest, staged, meta)
    end

    def note_thumbnail(blob, thumb)
      meta = blob.metadata
      updated = if thumb.nil? then meta.merge("preview" => false)
                elsif turned?(meta, thumb.metadata) then meta.merge("width" => meta["height"], "height" => meta["width"])
                end
      Store::Files.update_metadata(blob.id, updated) if updated
    end
  end
end
