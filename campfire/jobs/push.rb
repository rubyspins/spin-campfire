require "securerandom"
require "spin_jobs"
require_relative "../push"
require_relative "../store/database"
require_relative "push_queue"

module Campfire
  module Jobs
    # Sends one notification to one browser's push service. The server's jobs process runs
    # it beside the webhooks (jobs/webhooks.rb), so a slow push service never holds up chat.
    class PushDelivery
      def perform(job)
        parts = job.payload.split(":")
        subscription = Store[:push_subscriptions].where(id: parts[2].to_i).first
        return if subscription.nil? || !Campfire::Push.enabled?

        json = parts[0] == "test" ? test_notification(subscription) : message_notification(parts[1].to_i, subscription)
        return if json.empty?

        answered(post(subscription, json), subscription["id"].to_i)
      end

      # Gone for good (the browser unsubscribed or the service forgot it): the subscription goes.
      # Busy: later. Anything else not 2xx: never.
      def answered(result, subscription_id)
        if result.gone?
          Store[:push_subscriptions].where(id: subscription_id).delete
        elsif result.retry?
          raise SpinJobs::RetryLater.new("push service answered #{result.status}", result.retry_after * 1000)
        elsif !result.success?
          raise SpinJobs::Permanent, "push service answered #{result.status}"
        end
      end

      MESSAGE = Spinoff.from(:messages).join(:rooms, id: :room_id).join(:users, id: {messages: :creator_id})
        .left_join(:message_search_index, rowid: {messages: :id}).where(messages: {id: Spinoff::ARG})
        .select(messages: %i[room_id created_at], rooms: %i[name type], users: {name: :creator_name}, message_search_index: {body: :plain_text}).query

      # Rails' Room::MessagePusher: the author's name in a direct room, else the room's.
      def message_notification(message_id, subscription)
        message = MESSAGE.first(Store.db, message_id)
        return "" if message.nil?

        excerpt = Campfire::Push.excerpt(message["plain_text"].to_s)
        creator = message["creator_name"].to_s
        direct = message["type"].to_s == "Rooms::Direct"
        title = direct ? creator : message["name"].to_s
        body = direct ? excerpt : "#{creator}: #{excerpt}"
        room_id = message["room_id"].to_i
        Campfire::Push.notification(title, body, "/rooms/#{room_id}", badge(subscription), room_id, seconds(message["created_at"].to_s))
      end

      def test_notification(subscription)
        Campfire::Push.notification("Campfire Test", SecureRandom.uuid, "/users/me/push_subscriptions", badge(subscription), 0, 0.0)
      end

      # Rooms with something unread, the number on the app's icon.
      def badge(subscription)
        Store[:memberships].where(user_id: subscription["user_id"].to_i).exclude(unread_at: nil).count
      end

      # "2026-01-02 03:04:05.678901" as seconds since 1970, as Rails' created_at.to_f.
      def seconds(text)
        return 0.0 if text.length < 19

        time = Time.utc(text[0, 4].to_i, text[5, 2].to_i, text[8, 2].to_i, text[11, 2].to_i, text[14, 2].to_i, text[17, 2].to_i)
        fraction = text.length > 20 ? "0.#{text[20, text.length - 20]}".to_f : 0.0
        time.to_i + fraction
      end

      def post(subscription, json)
        browser = SpinWebPush::Subscription.new(endpoint: subscription["endpoint"].to_s,
          p256dh: subscription["p256dh_key"].to_s, auth: subscription["auth_key"].to_s)
        SpinWebPush.deliver(browser, json, vapid: Campfire::Push::VAPID, subject: subject)
      end

      # Who a push service writes to about trouble: the first administrator.
      def subject
        email = Store[:users].where(role: 1, status: 0).order(:id).get(:email_address)
        "mailto:#{email || "campfire@localhost"}"
      end
    end
  end
end
