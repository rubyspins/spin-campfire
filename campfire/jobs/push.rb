require "net/http"
require "openssl"
require "securerandom"
require "uri"
require "spin_jobs"
require_relative "../push"
require_relative "../store/database"
require_relative "push_queue"

module Campfire
  module Jobs
    # Sends one notification to one browser's push service. The server's jobs process runs
    # it beside the webhooks (jobs/webhooks.rb), so a slow push service never holds up chat.
    class PushDelivery
      TIMEOUT = 7

      def perform(job)
        parts = job.payload.split(":")
        subscription = Store.row("SELECT id, user_id, endpoint, p256dh_key, auth_key FROM push_subscriptions WHERE id = ?", [parts[2].to_i])
        return if subscription.nil? || !Campfire::Push.enabled?

        json = parts[0] == "test" ? test_notification(subscription) : message_notification(parts[1].to_i, subscription)
        return if json.empty?

        answered(post(subscription, json), subscription["id"].to_i)
      end

      # Gone for good (the browser unsubscribed or the service forgot it): the subscription goes.
      # Busy: later. Anything else not 2xx: never.
      def answered(code, subscription_id)
        if code == "404" || code == "410"
          Store[:push_subscriptions].where(id: subscription_id).delete
        elsif code == "429" || code.start_with?("5")
          raise SpinJobs::RetryLater.new("push service answered #{code}", @retry_after * 1000)
        elsif !code.start_with?("2")
          raise SpinJobs::Permanent, "push service answered #{code}"
        end
      end

      # Rails' Room::MessagePusher: the author's name in a direct room, else the room's.
      def message_notification(message_id, subscription)
        message = Store.row("SELECT m.id, m.room_id, m.created_at, r.name AS room_name, r.type, u.name AS creator_name, i.body AS plain_text " \
                            "FROM messages m JOIN rooms r ON r.id = m.room_id JOIN users u ON u.id = m.creator_id " \
                            "LEFT JOIN message_search_index i ON i.rowid = m.id WHERE m.id = ?", [message_id])
        return "" if message.nil?

        excerpt = Campfire::Push.excerpt(message["plain_text"].to_s)
        creator = message["creator_name"].to_s
        direct = message["type"].to_s == "Rooms::Direct"
        title = direct ? creator : message["room_name"].to_s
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

      # The answer's status. @retry_after keeps the seconds it asks to wait, or 0. The body
      # is read and dropped.
      def post(subscription, json)
        endpoint = subscription["endpoint"].to_s
        uri = URI(endpoint)
        request = Net::HTTP::Post.new(uri.request_uri)
        request["content-type"] = "application/octet-stream"
        request["content-encoding"] = "aes128gcm"
        request["ttl"] = Campfire::Push::TTL.to_s
        request["urgency"] = "high"
        request["authorization"] = Campfire::Push.authorization(endpoint, subject)
        request.body = Campfire::Push.encrypt(json, subscription["p256dh_key"].to_s, subscription["auth_key"].to_s)
        deliver(connection(uri), request)
      end

      def connection(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = TIMEOUT
        http.read_timeout = TIMEOUT
        http.write_timeout = TIMEOUT
        http
      end

      def deliver(http, request)
        code = ""
        @retry_after = 0
        http.start do |connection|
          connection.request(request) { |response| code = answer(response) }
        end
        code
      end

      # Its status. The body is read in chunks and dropped.
      def answer(response)
        response.read_body { |_chunk| nil }
        @retry_after = response["retry-after"].to_s.to_i.clamp(0, 3600)
        response.code.to_s
      end

      # Who a push service writes to about trouble: the first administrator.
      def subject
        email = Store.row("SELECT email_address FROM users WHERE role = 1 AND status = 0 ORDER BY id LIMIT 1", [])
        email.nil? ? "mailto:campfire@localhost" : "mailto:#{email["email_address"]}"
      end
    end
  end
end
