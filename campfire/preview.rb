require "spin_storage/preview"
require_relative "media"
require_relative "store/files"

module Campfire
  # Stills of videos and PDFs via SpinStorage::Preview, stored as thumbnail variants.
  module Preview
    extend self

    def make(blob)
      files = Store.files
      digest = Media.thumb_digest
      existing = files.find_variant(Store.db, blob.id, digest)
      return existing if files.on_disk?(existing)
      return nil unless SpinStorage::Media.previewable?(blob.content_type) && files.on_disk?(blob)

      base = files.temp_path
      store_still(blob, digest, SpinStorage::Preview.extract(blob.path, blob.content_type, base))
    rescue SpinStorage::Preview::Failed, Vips::Error, SystemCallError => e
      warn "Posted #{blob.filename.inspect} without a preview: #{e.message.lines.first.to_s.chomp}"
      nil
    ensure
      SpinStorage.remove_file("#{base}.webp") if base
    end

    private

    def store_still(blob, digest, still)
      files = Store.files
      staged = files.stage_path(still.path, filename: SpinStorage::Media.variant_filename(blob.filename, "webp"), content_type: "image/webp")
      meta = { "identified" => true, "analyzed" => true, "width" => still.width, "height" => still.height }
      made = files.keep_variant(blob.id, digest, staged, meta)
      if blob.metadata["width"].to_i <= 0 || blob.metadata["height"].to_i <= 0
        files.update_metadata(Store.db, blob.id, blob.metadata.merge("width" => still.width, "height" => still.height))
      end
      made
    end
  end
end
