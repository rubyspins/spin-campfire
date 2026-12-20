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
    SAFE_INLINE_TYPES = %w[
      image/png image/jpeg image/gif image/webp
      video/mp4 video/webm video/quicktime
      audio/mpeg audio/mp4 audio/ogg audio/wav audio/flac
      application/pdf
    ].freeze

    # Types that get a still from a job (preview.rb).
    PREVIEWABLE_TYPES = %w[video/mp4 video/quicktime video/webm application/pdf].freeze

    MAX_PIXELS = 250_000_000
    MAX_DIMENSION = 65_535

    VariantSpec = Struct.new(:name, :width, :height, :ext, :content_type, :digest)

    VARIANTS = {
      thumb: VariantSpec.new(:thumb, 1200, 800, "webp", "image/webp", Digest::SHA256.base64digest("resize_to_limit:1200x800:webp")),
      avatar: VariantSpec.new(:avatar, 512, 512, "webp", "image/webp", Digest::SHA256.base64digest("resize_to_limit:512x512:webp")),
      logo: VariantSpec.new(:logo, 512, 512, "png", "image/png", Digest::SHA256.base64digest("resize_to_limit:512x512:png")),
      small_logo: VariantSpec.new(:small_logo, 192, 192, "png", "image/png", Digest::SHA256.base64digest("resize_to_limit:192x192:png"))
    }.freeze

    def image_type?(content_type) = IMAGE_TYPES.include?(content_type)
    def previewable?(content_type) = PREVIEWABLE_TYPES.include?(content_type)
    def inline_allowed?(content_type) = SAFE_INLINE_TYPES.include?(content_type)
    def thumb_digest = VARIANTS.fetch(:thumb).digest

    def dimensions_allowed?(width, height)
      width > 0 && height > 0 && width <= MAX_DIMENSION && height <= MAX_DIMENSION && width * height <= MAX_PIXELS
    end

    # Reads image dimensions lazily from the header without decoding pixels.
    # Damaged images stay downloadable without a thumbnail.
    def analyze(path, content_type)
      return {"identified" => true} unless image_type?(content_type)

      image = Vips::Image.new_from_file(path)
      width = image.width
      height = image.height
      if width > 0 && height > 0
        meta = {"identified" => true, "analyzed" => true, "width" => width, "height" => height}
        meta["preview"] = false unless dimensions_allowed?(width, height)
        meta
      else
        {"identified" => true, "analyzed" => false, "preview" => false}
      end
    rescue Vips::Error
      {"identified" => true, "analyzed" => false, "preview" => false}
    end

    # Returns the cached variant blob, generating and storing it on demand if allowed.
    # Returns nil when the source isn't a decodable image within dimension limits.
    def variant(blob, name)
      spec = VARIANTS.fetch(name)
      existing = Store::Files.find_variant_blob(blob.id, spec.digest)
      return existing if Store::Files.on_disk?(existing)
      return nil if name == :thumb && blob.metadata["preview"] == false
      return nil unless resizable?(blob)

      resize(blob, spec)
    end

    # Generates the message thumbnail on upload; marks preview false if pixel decoding fails.
    # The thumbnail follows the camera's orientation and the header's size doesn't, so a
    # thumbnail turned the other way swaps the stored width and height. A video or a PDF
    # gets its still from a job instead.
    def prepare_thumbnail(blob)
      type = blob.content_type
      if previewable?(type)
        Jobs::PreviewQueue.enqueue(blob.id)
        return nil
      end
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
      stem = "image" if stem.empty?
      "#{stem}.#{ext}"
    end

    # An image the header says is within limits, or doesn't say.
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
      begin
        resized.write_to_file(path)
        store_resized(blob, spec, path, resized)
      ensure
        Store::Files.delete_file(path) # gone once stored
      end
    rescue Vips::Error
      nil
    end

    def store_resized(blob, spec, path, image)
      meta = JSON.generate({"identified" => true, "analyzed" => true, "width" => image.width, "height" => image.height})
      staged = Store::Files.stage_path(path, filename: variant_filename(blob.filename, spec.ext), content_type: spec.content_type)
      Store::Files.store_variant(blob.id, spec.digest, staged, meta)
    end

    # No thumbnail: no preview. A turned one: the stored size turns too.
    def note_thumbnail(blob, thumb)
      meta = blob.metadata
      if thumb.nil?
        updated = meta.merge("preview" => false)
      elsif turned?(meta, thumb.metadata)
        updated = meta.merge("width" => meta["height"], "height" => meta["width"])
      else
        return
      end
      Store::Files.update_metadata(blob.id, JSON.generate(updated))
    end
  end
end
