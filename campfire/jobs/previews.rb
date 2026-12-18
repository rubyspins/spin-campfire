# frozen_string_literal: true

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
          row = Store.row("SELECT a.id FROM active_storage_attachments a JOIN messages m ON m.id = a.record_id " \
                          "WHERE a.blob_id = ? AND a.record_type = 'Message' AND a.name = 'attachment' LIMIT 1", [job.payload.to_i])
          return if row.nil?
          attachment = Store::Files.find_attachment(row["id"].to_i)
          return if attachment.nil?
          had = !Store::Files.find_variant_blob(attachment.blob.id, Media.thumb_digest).nil?
          made = Preview.make(attachment.blob)
          Cable::Live.message_changed(attachment.room_id, "update", attachment.record_id) unless made.nil? || had
        end
      end
    end
  end
end
