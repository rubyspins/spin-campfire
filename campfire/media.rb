require "digest"
require "spin_jobs"
require "spin_storage/media"
require_relative "store/files"

module Campfire
  # Active Storage variants over SpinStorage::Media (libvips).
  module Media
    extend self

    VariantSpec = Struct.new(:name, :width, :height, :ext, :content_type, :digest)

    def spec(name, width, height, ext)
      VariantSpec.new(name, width, height, ext, "image/#{ext}", Digest::SHA256.base64digest("resize_to_limit:#{width}x#{height}:#{ext}"))
    end

    VARIANTS = {
      thumb: spec(:thumb, 1200, 800, "webp"), avatar: spec(:avatar, 512, 512, "webp"),
      logo: spec(:logo, 512, 512, "png"), small_logo: spec(:small_logo, 192, 192, "png")
    }.freeze

    def shown?(type, width, height) = SpinStorage::Media.image_type?(type) && SpinStorage::Media.dimensions_allowed?(width, height)
    def thumb_digest = VARIANTS.fetch(:thumb).digest

    def variant(blob, name)
      spec = VARIANTS.fetch(name)
      existing = Store.files.find_variant(Store.db, blob.id, spec.digest)
      return existing if Store.files.on_disk?(existing)
      return nil if (name == :thumb && blob.metadata["preview"] == false) || !resizable?(blob)

      resize(blob, spec)
    end

    def prepare_thumbnail(blob)
      type = blob.content_type
      if SpinStorage::Media.previewable?(type)
        SpinJobs::Queue.new(Store.db).enqueue("preview-#{blob.id}", "preview", blob.id.to_s, max_attempts: 3)
        return nil
      end
      return nil unless SpinStorage::Media.image_type?(type) && blob.metadata["preview"] != false

      thumb = variant(blob, :thumb)
      note_thumbnail(blob, thumb)
      thumb
    end

    private

    def resizable?(blob)
      return false unless SpinStorage::Media.image_type?(blob.content_type) && Store.files.on_disk?(blob)

      width = blob.metadata["width"].to_i
      height = blob.metadata["height"].to_i
      width <= 0 || height <= 0 || SpinStorage::Media.dimensions_allowed?(width, height)
    end

    def resize(blob, spec)
      path = Store.files.temp_path(".#{spec.ext}")
      size = SpinStorage::Media.resize(blob.path, path, width: spec.width, height: spec.height) or return nil

      meta = { "identified" => true, "analyzed" => true, "width" => size[0], "height" => size[1] }
      staged = Store.files.stage_path(path, filename: SpinStorage::Media.variant_filename(blob.filename, spec.ext), content_type: spec.content_type)
      Store.files.keep_variant(blob.id, spec.digest, staged, meta)
    ensure
      SpinStorage.remove_file(path) if path
    end

    def note_thumbnail(blob, thumb)
      meta = blob.metadata
      updated = if thumb.nil? then meta.merge("preview" => false)
                elsif SpinStorage::Media.turned?(meta, thumb.metadata) then meta.merge("width" => meta["height"], "height" => meta["width"])
                end
      Store.files.update_metadata(Store.db, blob.id, updated) if updated
    end
  end
end
