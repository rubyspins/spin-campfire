require "securerandom"
require "spin_jobs"
require_relative "../push"
require_relative "../store/database"
require_relative "../ui/models"
require_relative "push_queue"

module Campfire
  module Jobs
    # Sends one notification to one browser's push service.
    class PushDelivery
      MESSAGE = Spinoff.from(:messages).join(:rooms, id: :room_id).join(:users, id: { messages: :creator_id })
        .left_join(:message_search_index, rowid: { messages: :id }).where(messages: { id: Spinoff::ARG })
        .select(messages: %i[room_id
                             created_at], rooms: %i[name type], users: { name: :creator_name }, message_search_index: { body: :plain_text }).query

      def perform(job)
        kind, id, subscription_id = job.payload.split(":")
        return notify_listeners(id.to_i) if subscription_id.nil?

        notify_browser(kind, id.to_i, subscription_id.to_i)
      end

      def notify_browser(kind, message_id, subscription_id)
        subscription = Store[:push_subscriptions].where(id: subscription_id).first
        return if subscription.nil? || !Campfire::Push.enabled?

        json = kind == "test" ? test_notification(subscription) : message_notification(message_id, subscription)
        answered(post(subscription, json), subscription_id) unless json.empty?
      end

      def notify_listeners(message_id)
        message = Store[:messages].where(id: message_id).first or return
        html = Store[:action_text_rich_texts].where(record_type: "Message", record_id: message_id, name: "body").get(:body).to_s
        PushQueue.notify(message_id, message["room_id"].to_i, message["creator_id"].to_i, html)
      end

      def answered(result, subscription_id)
        if result.gone? then Store[:push_subscriptions].where(id: subscription_id).delete
        elsif result.retry? then raise SpinJobs::RetryLater.new("push service answered #{result.status}", result.retry_after * 1000)
        elsif !result.success? then raise SpinJobs::Permanent, "push service answered #{result.status}"
        end
      end

      def message_notification(message_id, subscription)
        message = MESSAGE.first(Store.db, message_id) or return ""

        excerpt = Campfire::Push.excerpt(message["plain_text"].to_s)
        creator = message["creator_name"].to_s
        direct = message["type"].to_s == "Rooms::Direct"
        room_id = message["room_id"].to_i
        Campfire::Push.notification(direct ? creator : message["name"].to_s, direct ? excerpt : "#{creator}: #{excerpt}",
          "/rooms/#{room_id}", badge(subscription), room_id, UI::Clock.seconds(message["created_at"].to_s))
      end

      def test_notification(subscription)
        Campfire::Push.notification("Campfire Test", SecureRandom.uuid, "/users/me/push_subscriptions", badge(subscription), 0, 0.0)
      end

      def badge(subscription) = Store[:memberships].where(user_id: subscription["user_id"].to_i).exclude(unread_at: nil).count

      def post(subscription, json)
        browser = SpinWebPush::Subscription.new(endpoint: subscription["endpoint"].to_s,
          p256dh: subscription["p256dh_key"].to_s, auth: subscription["auth_key"].to_s)
        email = Store[:users].where(role: 1, status: 0).order(:id).get(:email_address)
        SpinWebPush.deliver(browser, json, vapid: Campfire::Push::VAPID, subject: "mailto:#{email || "campfire@localhost"}")
      end
    end
  end
end
