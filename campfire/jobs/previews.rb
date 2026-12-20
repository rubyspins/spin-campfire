require "spin_jobs"
require_relative "../cable/live"
require_relative "../preview"
require_relative "../store/files"
require_relative "preview_queue"

module Campfire
  module Jobs
    module Previews
      # One job: the still of one blob. Open pages draw the message again once it exists.
      class Still
        def perform(job)
          id = Store[:active_storage_attachments].where(blob_id: job.payload.to_i, record_type: "Message", name: "attachment").get(:id)
          attachment = Store::Files.find_attachment(id.to_i)
          return if attachment.nil?

          had = !Store::Files.find_variant_blob(attachment.blob.id, Media.thumb_digest).nil?
          made = Preview.make(attachment.blob)
          Cable::Live.message_changed(attachment.room_id, "update", attachment.record_id) unless made.nil? || had
        end
      end
    end
  end
end
