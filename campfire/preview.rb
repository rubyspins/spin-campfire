require "securerandom"
require "spin_storage/preview"
require_relative "media"
require_relative "store/files"

module Campfire
  # Stills of videos and PDFs via SpinStorage::Preview, stored as thumbnail variants.
  module Preview
    extend self

    def make(blob)
      digest = Media.thumb_digest
      existing = Store::Files.find_variant_blob(blob.id, digest)
      return existing if Store::Files.on_disk?(existing)
      return nil unless Media.previewable?(blob.content_type) && Store::Files.on_disk?(blob)

      base = temp_base
      store_still(blob, digest, SpinStorage::Preview.extract(blob.path, blob.content_type, base))
    rescue SpinStorage::Preview::Failed, Vips::Error, SystemCallError => e
      warn "Posted #{blob.filename.inspect} without a preview: #{e.message.lines.first.to_s.chomp}"
      nil
    ensure
      Store::Files.delete_file("#{base}.webp") if base
    end

    private

    def temp_base
      Store.make_directory(Store::Files.root)
      File.join(Store::Files.root, "tmp_#{SecureRandom.hex(8)}")
    end

    def store_still(blob, digest, still)
      staged = Store::Files.stage_path(still.path, filename: Media.variant_filename(blob.filename, "webp"), content_type: "image/webp")
      meta = {"identified" => true, "analyzed" => true, "width" => still.width, "height" => still.height}
      made = Store::Files.store_variant(blob.id, digest, staged, meta)
      if blob.metadata["width"].to_i <= 0 || blob.metadata["height"].to_i <= 0
        Store::Files.update_metadata(blob.id, blob.metadata.merge("width" => made.metadata["width"].to_i, "height" => made.metadata["height"].to_i))
      end
      made
    end
  end
end
