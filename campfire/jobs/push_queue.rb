require "securerandom"
require "spin_jobs"
require_relative "../push"
require_relative "../store/database"
require_relative "../store/presence"
require_relative "webhook_queue"

module Campfire
  module Jobs
    # Who gets a notification for a message, from Rails' Room::MessagePusher. As in Rails, a
    # post queues one job, and that job works out who hears of it (notify).
    module PushQueue
      extend self

      HANDLER = "push"
      ATTEMPTS = 4
      ANY = Spinoff.from(:push_subscriptions).where("id > 0").select(:id).limit(1).query
      SUBSCRIPTIONS = Spinoff.from(:push_subscriptions).join(:users, id: :user_id).join(:memberships, user_id: { push_subscriptions: :user_id })
        .where(users: { status: 0 }, memberships: { room_id: Spinoff::ARG, involvement: %w[everything mentions] })
        .where("push_subscriptions.user_id != ?", Spinoff::ARG)
        .where("memberships.connected_at IS NULL OR memberships.connected_at < ?", Spinoff::ARG)
        .order(push_subscriptions: :id).select(push_subscriptions: %i[id user_id], memberships: :involvement).query

      def enqueue(message_id)
        return unless Campfire::Push.enabled? && ANY.first(Store.db)

        SpinJobs::Queue.new(Store.db).enqueue("push-#{message_id}", HANDLER, "message:#{message_id}", max_attempts: ATTEMPTS)
      end

      # A job for each subscription, so that each is retried on its own.
      def notify(message_id, room_id, creator_id, html)
        ids = listeners(room_id, creator_id, html)
        return if ids.empty?

        SpinJobs::Queue.new(Store.db).enqueue_many HANDLER, ids.map { |id| "push-#{message_id}-#{id}" },
          ids.map { |id| "message:#{message_id}:#{id}" }, max_attempts: ATTEMPTS
      end

      def listeners(room_id, creator_id, html)
        followers, others = SUBSCRIPTIONS.select_rows(Store.db, room_id, creator_id, Store::Presence.cutoff)
          .partition { |_id, _user_id, involvement| involvement == "everything" }
        mentioned = others.empty? ? [] : WebhookQueue.mentioned(html)
        (followers + others.select { |_id, user_id| mentioned.include?(user_id.to_i) }).map { |id, *| id.to_i }
      end

      def enqueue_test(subscription_id)
        SpinJobs::Queue.new(Store.db).enqueue("push-test-#{SecureRandom.uuid}", HANDLER, "test:0:#{subscription_id}", max_attempts: ATTEMPTS)
      end
    end
  end
end
