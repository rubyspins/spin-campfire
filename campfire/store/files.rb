# frozen_string_literal: true

require "digest"
require "json"
require "road"
require "securerandom"
require_relative "database"

module Campfire
  module Store
    # Active Storage blobs, attachments, variants and files on disk. Uses Rails'
    # two-level directory layout (<root>/<key[0,2]>/<key[2,2]>/<key>) so a Rails
    # storage directory opens as is.
    module Files
      extend self

      class TooLargeError < StandardError; end

      SIZE_UNITS = {"" => 1, "b" => 1, "kb" => 1024, "mb" => 1024 * 1024, "gb" => 1024 * 1024 * 1024}

      # A size as Rails Campfire reads MAX_ATTACHMENT_SIZE: 1048576, 314kb, 25MB or 1.5 GB, units in
      # 1024s. Nil for anything else and for 0, which means no limit there; here a request always has one.
      def parse_size(value)
        found = value.to_s.strip.downcase.match(/\A(\d+(?:\.\d+)?) *([kmg]?b)?\z/)
        return nil if found.nil?
        bytes = (found[1].to_f * SIZE_UNITS.fetch(found[2].to_s, 1)).floor
        bytes > 0 ? bytes : nil
      end

      # MAX_UPLOAD_BYTES, else Rails' MAX_ATTACHMENT_SIZE, else 25 MiB.
      def max_file_bytes
        own = ENV["MAX_UPLOAD_BYTES"].to_s
        return own.to_i unless own.empty?
        parse_size(ENV["MAX_ATTACHMENT_SIZE"].to_s) || 25 * 1024 * 1024
      end

      MAX_FILE_BYTES = max_file_bytes
      MAX_BODY_BYTES = MAX_FILE_BYTES + 1_048_576
      CHUNK = 65_536
      VALID_KEY = /\A[A-Za-z0-9]{16,64}\z/

      Staged = Struct.new(:key, :filename, :byte_size, :checksum, :content_type, :path)
      Blob = Struct.new(:id, :key, :filename, :content_type, :byte_size, :checksum, :metadata, :path)
      Attachment = Struct.new(:id, :record_id, :room_id, :blob)

      def root
        configured = ENV["STORAGE_PATH"].to_s
        return configured unless configured.empty?
        db_dir = File.dirname(Store.path)
        File.basename(db_dir) == "db" ? File.join(File.dirname(db_dir), "files") : File.join(db_dir, "files")
      end

      def new_key = SecureRandom.hex(14)

      def path_for(key)
        raise ArgumentError, "invalid blob key" unless key.match?(VALID_KEY)
        File.join(root, key[0, 2], key[2, 2], key)
      end

      def sanitize_filename(name)
        base = name.to_s.dup.force_encoding(Encoding::UTF_8)
        base = base.scrub("") unless base.valid_encoding?
        base = base.tr("\\", "/").split("/").last.to_s
        base = base.gsub(/[\x00-\x1F\x7F]/, "").strip
        base = base.sub(/\A\.+/, "")
        base = base[0, 200].to_s.strip
        base.empty? ? "upload" : base
      end

      # Content type from file magic bytes, never from the client's header or extension.
      # SVG, HTML and anything unrecognized become application/octet-stream.
      def sniff(path)
        bytes = File.open(path, "rb") { |io| io.read(512) } || "".b
        return "image/png" if bytes.start_with?("\x89PNG\r\n\x1A\n".b)
        return "image/jpeg" if bytes.start_with?("\xFF\xD8\xFF".b)
        return "image/gif" if bytes.start_with?("GIF87a".b) || bytes.start_with?("GIF89a".b)
        return "image/webp" if bytes.bytesize >= 12 && bytes[0, 4] == "RIFF".b && bytes[8, 4] == "WEBP".b
        return "application/pdf" if bytes.start_with?("%PDF-".b)
        if bytes.bytesize >= 12 && bytes[4, 4] == "ftyp".b
          brand = bytes[8, 4]
          return "audio/mp4" if brand == "M4A ".b || brand == "M4B ".b
          return "video/quicktime" if brand == "qt  ".b
          return "video/mp4"
        end
        return "video/webm" if bytes.start_with?("\x1A\x45\xDF\xA3".b) && bytes.include?("webm".b)
        return "audio/ogg" if bytes.start_with?("OggS".b)
        return "audio/wav" if bytes.bytesize >= 12 && bytes[0, 4] == "RIFF".b && bytes[8, 4] == "WAVE".b
        return "audio/flac" if bytes.start_with?("fLaC".b)
        if bytes.start_with?("ID3".b) || (bytes.bytesize >= 2 && bytes.getbyte(0) == 0xFF && (bytes.getbyte(1) & 0xE0) == 0xE0)
          return "audio/mpeg"
        end
        "application/octet-stream"
      end

      # Streams the file in fixed chunks so large uploads keep memory flat.
      def checksum_md5(path)
        digest = Digest::MD5.new
        moved = 0
        File.open(path, "rb") do |io|
          while (chunk = io.read(CHUNK))
            digest.update(chunk)
            moved = Road.collect_every(moved + chunk.bytesize)
          end
        end
        digest.base64digest
      end

      # Moves a Road::Upload into the Active Storage tree and returns its Staged record.
      # Call discard(staged) if the database write does not commit.
      def stage(upload)
        dest = nil
        raise TooLargeError, "file exceeds #{MAX_FILE_BYTES} bytes" if upload.size > MAX_FILE_BYTES
        key = new_key
        dest = path_for(key)
        Store.make_directory(File.dirname(dest))
        upload.save_as(dest)
        byte_size = File.size(dest)
        if byte_size > MAX_FILE_BYTES
          delete_file(dest)
          raise TooLargeError, "file exceeds #{MAX_FILE_BYTES} bytes"
        end
        Staged.new(key, sanitize_filename(upload.filename), byte_size, checksum_md5(dest), sniff(dest), dest)
      rescue StandardError
        delete_file(dest) unless dest.nil?
        raise
      end

      # Moves a generated local file (such as a thumbnail) into the Active Storage tree.
      def stage_path(source_path, filename:, content_type:)
        dest = nil
        key = new_key
        dest = path_for(key)
        Store.make_directory(File.dirname(dest))
        begin
          File.rename(source_path, dest)
        rescue SystemCallError
          Road.copy_file(source_path, dest)
          delete_file(source_path)
        end
        File.chmod(0o644, dest)
        Staged.new(key, sanitize_filename(filename), File.size(dest), checksum_md5(dest), content_type, dest)
      rescue StandardError
        delete_file(dest) unless dest.nil?
        raise
      end

      def discard(staged)
        delete_file(staged.path) unless staged.nil?
      end

      def delete_file(path)
        return if path.nil? || path.empty?
        File.delete(path) if File.exist?(path)
        storage = root
        dir = File.dirname(path)
        if dir != storage && dir.start_with?("#{storage}/")
          Dir.rmdir(dir) if Dir.exist?(dir)
          parent = File.dirname(dir)
          Dir.rmdir(parent) if parent != storage && parent.start_with?("#{storage}/") && Dir.exist?(parent)
        end
      rescue SystemCallError
        nil
      end

      def insert_blob(staged, metadata_json)
        Store[:active_storage_blobs].insert(
          key: staged.key,
          filename: staged.filename,
          content_type: staged.content_type,
          metadata: metadata_json,
          service_name: "local",
          byte_size: staged.byte_size,
          checksum: staged.checksum,
          created_at: Store.now
        )
      end

      def attach(record_type, record_id, name, blob_id)
        Store[:active_storage_attachments].insert(
          name: name,
          record_type: record_type,
          record_id: record_id,
          blob_id: blob_id,
          created_at: Store.now
        )
      end

      def update_metadata(blob_id, metadata_json)
        Store[:active_storage_blobs].where(id: blob_id).update(metadata: metadata_json)
      end

      def replace_attachment(record_type, record_id, name, staged, metadata_json)
        old_blob_ids = []
        blob_id = 0
        Store.db.transaction(immediate: true) do
          attached = Store[:active_storage_attachments].where(record_type: record_type, record_id: record_id, name: name)
          old_blob_ids = Store.ids(attached, :blob_id)
          attached.delete
          blob_id = insert_blob(staged, metadata_json)
          attach(record_type, record_id, name, blob_id)
        end
        purge_blobs(old_blob_ids) unless old_blob_ids.empty?
        blob_id
      rescue StandardError
        discard(staged)
        raise
      end

      def find_attachment(id)
        row = Store.row(
          "SELECT a.id AS attachment_id, a.record_id, m.room_id, " \
          "b.id AS blob_id, b.key, b.filename, b.content_type, b.byte_size, b.checksum, b.metadata " \
          "FROM active_storage_attachments a " \
          "JOIN active_storage_blobs b ON b.id = a.blob_id " \
          "JOIN messages m ON m.id = a.record_id " \
          "WHERE a.id = ? AND a.record_type = 'Message' AND a.name = 'attachment' LIMIT 1",
          [id]
        )
        return nil if row.nil?
        Attachment.new(row["attachment_id"].to_i, row["record_id"].to_i, row["room_id"].to_i, blob_from(row))
      end

      def find_attached_blob(record_type, record_id, name)
        row = Store.row(
          "SELECT b.id AS blob_id, b.key, b.filename, b.content_type, b.byte_size, b.checksum, b.metadata " \
          "FROM active_storage_attachments a JOIN active_storage_blobs b ON b.id = a.blob_id " \
          "WHERE a.record_type = ? AND a.record_id = ? AND a.name = ? ORDER BY a.id DESC LIMIT 1",
          [record_type, record_id, name]
        )
        row.nil? ? nil : blob_from(row)
      end

      def find_variant_blob(blob_id, digest)
        row = Store.row(
          "SELECT b.id AS blob_id, b.key, b.filename, b.content_type, b.byte_size, b.checksum, b.metadata " \
          "FROM active_storage_variant_records v " \
          "JOIN active_storage_attachments a ON a.record_type = 'ActiveStorage::VariantRecord' AND a.record_id = v.id AND a.name = 'image' " \
          "JOIN active_storage_blobs b ON b.id = a.blob_id " \
          "WHERE v.blob_id = ? AND v.variation_digest = ? LIMIT 1",
          [blob_id, digest]
        )
        row.nil? ? nil : blob_from(row)
      end

      # Records a newly generated variant, or discards it if another worker stored it first.
      def store_variant(blob_id, digest, staged, metadata_json)
        existing = nil
        created_id = 0
        Store.db.transaction(immediate: true) do
          existing = find_variant_blob(blob_id, digest)
          next unless existing.nil?
          Store[:active_storage_variant_records].where(blob_id: blob_id, variation_digest: digest).delete
          created_id = insert_blob(staged, metadata_json)
          variant_id = Store[:active_storage_variant_records].insert(blob_id: blob_id, variation_digest: digest)
          attach("ActiveStorage::VariantRecord", variant_id, "image", created_id)
        end
        if existing
          discard(staged)
          return existing
        end
        Blob.new(created_id, staged.key, staged.filename, staged.content_type, staged.byte_size, staged.checksum, parse_metadata(metadata_json), staged.path)
      rescue StandardError
        discard(staged)
        raise
      end

      def attachments_for_messages(message_ids, thumb_digest)
        return [] if message_ids.empty?
        Store.rows(
          "SELECT a.id AS attachment_id, a.record_id AS message_id, " \
          "b.id AS blob_id, b.filename, b.content_type, b.metadata, " \
          "EXISTS (SELECT 1 FROM active_storage_variant_records v " \
          "  JOIN active_storage_attachments va ON va.record_type = 'ActiveStorage::VariantRecord' AND va.record_id = v.id AND va.name = 'image' " \
          "  WHERE v.blob_id = b.id AND v.variation_digest = ?) AS has_thumb " \
          "FROM active_storage_attachments a JOIN active_storage_blobs b ON b.id = a.blob_id " \
          "WHERE a.record_type = 'Message' AND a.name = 'attachment' AND a.record_id IN (#{Store::IDS})",
          [thumb_digest, Store.id_list(message_ids)]
        )
      end

      def blob_ids_for_messages(message_ids)
        return [] if message_ids.empty?
        Store.ids(Store[:active_storage_attachments].where(record_type: "Message", record_id: message_ids).distinct, :blob_id)
      end

      # Deletes blobs that no attachment references anymore, along with their variants and
      # files on disk. Disk files are unlinked after the transaction commits.
      def purge_blobs(blob_ids)
        ids = blob_ids.map(&:to_i).uniq.reject { |id| id <= 0 }
        return if ids.empty?
        keys_to_delete = []
        Store.db.transaction(immediate: true) do
          unreferenced = unattached(ids)
          next if unreferenced.empty?
          variant_ids = Store.ids(Store[:active_storage_variant_records].where(blob_id: unreferenced))
          variant_blob_ids = []
          unless variant_ids.empty?
            images = Store[:active_storage_attachments].where(record_type: "ActiveStorage::VariantRecord", record_id: variant_ids)
            variant_blob_ids = Store.ids(images.distinct, :blob_id)
            images.delete
            Store[:active_storage_variant_records].where(id: variant_ids).delete
          end
          blobs = Store[:active_storage_blobs].where(id: (unreferenced + unattached(variant_blob_ids)).uniq)
          keys_to_delete = blobs.select_map(:key).map(&:to_s)
          blobs.delete
        end
        keys_to_delete.each do |key|
          delete_file(path_for(key)) if key.match?(VALID_KEY)
        end
      end

      def unattached(blob_ids) = blob_ids - Store.ids(Store[:active_storage_attachments].where(blob_id: blob_ids), :blob_id)

      def parse_metadata(raw)
        text = raw.to_s
        return {} if text.empty?
        parsed = JSON.parse(text)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end

      def blob_from(row)
        key = row["key"].to_s
        path = key.match?(VALID_KEY) ? path_for(key) : ""
        Blob.new(row["blob_id"].to_i, key, row["filename"].to_s, row["content_type"].to_s,
          row["byte_size"].to_i, row["checksum"].to_s, parse_metadata(row["metadata"]), path)
      end
    end
  end
end
