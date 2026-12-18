# frozen_string_literal: true

require "spin_jobs"
require_relative "../store/database"

module Campfire
  module Jobs
    # Stills of posted videos and PDFs, made in the server's jobs process (jobs/previews.rb),
    # as Rails makes them when a message is posted.
    module PreviewQueue
      extend self

      HANDLER = "preview"

      # One job per blob: the key keeps a second one out.
      def enqueue(blob_id)
        SpinJobs::Queue.new(Store.db).enqueue("preview-#{blob_id}", HANDLER, blob_id.to_s, max_attempts: 3)
      end
    end
  end
end
