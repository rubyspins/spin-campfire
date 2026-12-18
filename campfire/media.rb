# frozen_string_literal: true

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
      return existing if existing && !existing.path.empty? && File.file?(existing.path)
      return nil unless image_type?(blob.content_type)
      return nil if blob.path.empty? || !File.file?(blob.path)

      meta = blob.metadata
      return nil if meta["preview"] == false && name == :thumb
      meta_w = meta["width"].to_i
      meta_h = meta["height"].to_i
      return nil if meta_w > 0 && meta_h > 0 && !dimensions_allowed?(meta_w, meta_h)

      tmp_path = nil
      begin
        image = Vips::Image.new_from_file("#{blob.path}[fail-on=error]")
        return nil unless dimensions_allowed?(image.width, image.height)

        resized = image.thumbnail_image(spec.width, height: spec.height, size: :down)
        Store.make_directory(Store::Files.root)
        tmp_path = File.join(Store::Files.root, "tmp_#{SecureRandom.hex(8)}.#{spec.ext}")
        resized.write_to_file(tmp_path)
        out_meta = JSON.generate({"identified" => true, "analyzed" => true, "width" => resized.width, "height" => resized.height})
        staged = Store::Files.stage_path(tmp_path, filename: variant_filename(blob.filename, spec.ext), content_type: spec.content_type)
        tmp_path = nil
        Store::Files.store_variant(blob.id, spec.digest, staged, out_meta)
      rescue Vips::Error
        nil
      ensure
        Store::Files.delete_file(tmp_path) unless tmp_path.nil?
      end
    end

    # Generates the message thumbnail on upload; marks preview false if pixel decoding fails.
    # The thumbnail follows the camera's orientation and the header's size doesn't, so a
    # thumbnail turned the other way swaps the stored width and height. A video or a PDF
    # gets its still from a job instead.
    def prepare_thumbnail(blob)
      if previewable?(blob.content_type)
        Jobs::PreviewQueue.enqueue(blob.id)
        return nil
      end
      return nil unless image_type?(blob.content_type)
      return nil if blob.metadata["preview"] == false
      result = variant(blob, :thumb)
      if result.nil?
        updated = blob.metadata.merge("preview" => false)
        Store::Files.update_metadata(blob.id, JSON.generate(updated))
      elsif turned?(blob.metadata, result.metadata)
        updated = blob.metadata.merge("width" => blob.metadata["height"], "height" => blob.metadata["width"])
        Store::Files.update_metadata(blob.id, JSON.generate(updated))
      end
      result
    end

    def turned?(original, thumb)
      (original["width"].to_i <=> original["height"].to_i) * (thumb["width"].to_i <=> thumb["height"].to_i) < 0
    end

    def variant_filename(filename, ext)
      stem = filename.sub(/\.[^.]+\z/, "")
      stem = "image" if stem.empty?
      "#{stem}.#{ext}"
    end
  end
end
