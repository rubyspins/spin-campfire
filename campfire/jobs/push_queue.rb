# frozen_string_literal: true

require "securerandom"
require "spin_jobs"
require_relative "../push"
require_relative "../store/database"
require_relative "../store/presence"
require_relative "webhook_queue"

module Campfire
  module Jobs
    # Who gets a notification for a message, from Rails' Room::MessagePusher: active people
    # who can see the room and don't have it open, never its author, who follow everything
    # in it or are mentioned. A direct room's members follow everything. jobs/push.rb sends.
    module PushQueue
      extend self

      HANDLER = "push"
      ATTEMPTS = 4 # a push service that is busy or down is asked again three times
      SUBSCRIPTIONS = "SELECT p.id, p.user_id, m.involvement FROM push_subscriptions p " \
                      "JOIN users u ON u.id = p.user_id AND u.status = 0 " \
                      "JOIN memberships m ON m.user_id = p.user_id AND m.room_id = ? " \
                      "WHERE p.user_id != ? AND m.involvement IN ('everything', 'mentions') " \
                      "AND (m.connected_at IS NULL OR m.connected_at < ?) ORDER BY p.id"

      # Call it inside the transaction that makes the message, so the jobs commit with it.
      def enqueue(message_id, room_id, creator_id, html)
        return unless Campfire::Push.enabled?
        rows = Store.rows(SUBSCRIPTIONS, [room_id, creator_id, Store::Presence.cutoff])
        return if rows.empty?
        mentioned = WebhookQueue.mentioned(html)
        queue = SpinJobs::Queue.new(Store.db)
        rows.each do |row|
          next unless row["involvement"].to_s == "everything" || mentioned.include?(row["user_id"].to_i)
          queue.enqueue("push-#{message_id}-#{row["id"]}", HANDLER, "message:#{message_id}:#{row["id"]}", max_attempts: ATTEMPTS)
        end
      end

      # The test notification on the subscriptions page.
      def enqueue_test(subscription_id)
        SpinJobs::Queue.new(Store.db).enqueue("push-test-#{SecureRandom.uuid}", HANDLER, "test:0:#{subscription_id}", max_attempts: ATTEMPTS)
      end
    end
  end
end
