require "spin_jobs"
require_relative "../store/database"
require_relative "previews"
require_relative "push"
require_relative "webhook_delivery"

module Campfire
  module Jobs
    # The jobs of the server's jobs process (bin/campfire.rb): chat bots' webhooks, push
    # notifications and the stills of videos and PDFs.
    module Webhooks
      extend self

      @worker = nil
      @worker_pid = 0

      # Runs what is due, at most ten jobs, so the jobs process can stop between passes.
      def work
        current = worker
        10.times do
          outcome = current.work_once
          break if outcome == :idle || outcome == :busy
        end
      end

      def worker
        return @worker if @worker && @worker_pid == Process.pid

        registry = SpinJobs::Registry.new.register(WebhookQueue::HANDLER, WebhookDelivery.new)
        registry.register(PushQueue::HANDLER, PushDelivery.new)
        registry.register(PreviewQueue::HANDLER, Previews::Still.new)
        @worker_pid = Process.pid
        @worker = SpinJobs::Worker.new(SpinJobs::Queue.new(Store.db), registry, lease_ms: 30_000, poll_ms: 0)
      end
    end
  end
end
