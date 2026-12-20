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
      SUBSCRIPTIONS = Spinoff.from(:push_subscriptions).join(:users, id: :user_id).join(:memberships, user_id: {push_subscriptions: :user_id})
        .where(users: {status: 0}, memberships: {room_id: Spinoff::ARG, involvement: %w[everything mentions]})
        .where("push_subscriptions.user_id != ?", Spinoff::ARG)
        .where("memberships.connected_at IS NULL OR memberships.connected_at < ?", Spinoff::ARG)
        .order(push_subscriptions: :id).select(push_subscriptions: %i[id user_id], memberships: :involvement).query

      # Call it inside the transaction that makes the message, so the jobs commit with it.
      def enqueue(message_id, room_id, creator_id, html)
        return unless Campfire::Push.enabled?

        ids = listeners(room_id, creator_id, html)
        return if ids.empty?

        keys = ids.map { |sub_id| "push-#{message_id}-#{sub_id}" }
        payloads = ids.map { |sub_id| "message:#{message_id}:#{sub_id}" }
        SpinJobs::Queue.new(Store.db).enqueue_many HANDLER, keys, payloads, max_attempts: ATTEMPTS
      end

      # The subscriptions of those who follow everything, and of those mentioned.
      def listeners(room_id, creator_id, html)
        rows = SUBSCRIPTIONS.select_rows(Store.db, room_id, creator_id, Store::Presence.cutoff)
        followers, others = rows.partition { |_id, _user_id, involvement| involvement == "everything" }
        mentioned = others.empty? ? [] : WebhookQueue.mentioned(html)
        (followers + others.select { |_id, user_id| mentioned.include?(user_id.to_i) }).map { |id, *| id.to_i }
      end

      # The test notification on the subscriptions page.
      def enqueue_test(subscription_id)
        SpinJobs::Queue.new(Store.db).enqueue("push-test-#{SecureRandom.uuid}", HANDLER, "test:0:#{subscription_id}", max_attempts: ATTEMPTS)
      end
    end
  end
end
