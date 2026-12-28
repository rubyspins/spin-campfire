require "road"
require "securerandom"
require "spin_storage/active_storage"
require_relative "database"
require_relative "../sizes"

module Campfire
  module Store
    # Active Storage's tables and files (SpinStorage), as Campfire's messages use them.
    class Files < SpinStorage::ActiveStorage
      MAX_FILE_BYTES = Sizes::MAX_ATTACHMENT_BYTES
      MAX_BODY_BYTES = MAX_FILE_BYTES + 1_048_576
      BATCH = 500

      Attachment = Struct.new(:id, :record_id, :room_id, :blob)

      IN_MESSAGES = ATTACHED.where(active_storage_attachments: { record_type: "Message", name: "attachment" })
      ATTACHMENT = IN_MESSAGES.join(:messages, id: { active_storage_attachments: :record_id }).where(active_storage_attachments: { id: ARG })
        .select({ active_storage_attachments: { id: :attachment_id, record_id: :record_id }, messages: :room_id }, COLUMNS).query
      OF_MESSAGES = IN_MESSAGES.where(active_storage_attachments: { record_id: LIST })
        .select({ active_storage_attachments: { id: :attachment_id, record_id: :message_id } }, COLUMNS).query

      def root
        configured = ENV["STORAGE_PATH"].to_s
        return configured unless configured.empty?

        Store.backend.files_root(Store.path)
      end

      # Where to make a file for stage_path: next to the others, so that moving it is a rename.
      def temp_path(ext = "")
        Store.make_directory(root)
        File.join(root, "tmp_#{SecureRandom.hex(8)}#{ext}")
      end

      def checksum(path)
        moved = 0
        SpinStorage.checksum_md5(path) { |bytes| moved = Road.collect_every(moved + bytes) }
      end

      def find_attachment(id)
        row = ATTACHMENT.first(Store.db, id)
        row && Attachment.new(row["attachment_id"].to_i, row["record_id"].to_i, row["room_id"].to_i, blob_from(row))
      end

      def attachments_for_messages(id_list) = OF_MESSAGES.all(Store.db, id_list)

      # Runs the block in a transaction, then deletes the files whose keys it returns.
      def write_and_remove = remove(Store.write { yield })

      def replace_attachment(record_type, record_id, name, staged, metadata)
        write_and_remove { replace(Store.db, record_type, record_id, name, staged, metadata) }
      rescue StandardError
        discard(staged)
        raise
      end

      def keep_variant(blob_id, digest, staged, metadata)
        stored = Store.write { store_variant(Store.db, blob_id, digest, staged, metadata) }
        discard(staged) unless stored.key == staged.key
        stored
      rescue StandardError
        discard(staged)
        raise
      end

      def delete_messages(messages)
        loop do
          keys = Store.write do
            ids = Store.ids(messages.order(:id).limit(BATCH))
            next nil if ids.empty?

            unused = detach(Store.db, "Message", ids)
            Store[:messages].where(id: ids).delete
            unused
          end
          break if keys.nil?

          remove(keys)
        end
      end
    end

    FILES = Files.new("", max_bytes: Files::MAX_FILE_BYTES)

    def files = FILES
  end
end
