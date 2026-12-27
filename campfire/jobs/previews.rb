require "spin_jobs"
require_relative "../cable/live"
require_relative "../preview"
require_relative "../store/files"

module Campfire
  module Jobs
    module Previews
      HANDLER = "preview"

      class Still
        def perform(job)
          id = Store[:active_storage_attachments].where(blob_id: job.payload.to_i, record_type: "Message", name: "attachment").get(:id)
          attachment = Store.files.find_attachment(id.to_i) or return

          had = !Store.files.find_variant(Store.db, attachment.blob.id, Media.thumb_digest).nil?
          made = Preview.make(attachment.blob)
          Cable::Live.message_changed(attachment.room_id, "update", attachment.record_id) unless made.nil? || had
        end
      end
    end
  end
end
