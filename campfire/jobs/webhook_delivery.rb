require "json"
require_relative "../cable/live"
require_relative "../content"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/messages"
require_relative "../store/users"
require_relative "webhook_client"
require_relative "webhook_queue"

module Campfire
  module Jobs
    # One job: sends one message to one chat bot and posts its 200 answer as the bot's reply,
    # from Rails' Webhook.
    class WebhookDelivery
      # Rails' Mime symbols, which name the file a bot sends back.
      EXTENSIONS = {"image/png" => "png", "image/jpeg" => "jpeg", "image/gif" => "gif", "image/webp" => "webp",
                    "image/svg+xml" => "svg", "image/bmp" => "bmp", "application/pdf" => "pdf", "application/json" => "json",
                    "application/zip" => "zip", "text/csv" => "csv", "application/xml" => "xml", "audio/mpeg" => "mp3",
                    "audio/ogg" => "ogg", "video/mp4" => "mp4", "video/webm" => "webm"}.freeze

      BOT = Spinoff.from(:users).join(:webhooks, user_id: :id)
        .where(users: {id: Spinoff::ARG, role: WebhookQueue::BOT, status: WebhookQueue::ACTIVE})
        .order(webhooks: :id).select(users: %i[id name bot_token], webhooks: :url).query

      MESSAGE = Store::Messages::FULL.join(:rooms, id: {messages: :room_id}).join(:users, id: {messages: :creator_id})
        .where(messages: {id: Spinoff::ARG})
        .select(messages: %i[id room_id creator_id], action_text_rich_texts: {body: :html}, message_search_index: {body: :plain_text},
          rooms: {name: :room_name}, users: {name: :creator_name}).query

      # Where a reply goes. A job that runs twice posts once, by its key.
      Destination = Struct.new(:room_id, :bot_id, :key)

      def perform(job)
        message_id, bot_id = job.payload.split(":").map(&:to_i)
        message = MESSAGE.first(Store.db, message_id)
        bot = BOT.first(Store.db, bot_id)
        return if message.nil? || bot.nil?

        publish(Destination.new(message["room_id"].to_i, bot_id, "webhook-#{message_id}"), ask(bot, payload(message, bot)))
      end

      private

      # What the bot answered, or the notice Rails posts in its name.
      def ask(bot, json)
        WebhookClient.post(bot["url"].to_s, json)
      rescue Net::OpenTimeout, Net::ReadTimeout
        notice("Failed to respond within #{WebhookClient::TIMEOUT} seconds")
      rescue WebhookClient::TooLarge
        notice("Failed to respond with a file larger than #{WebhookClient::MAX_REPLY_BYTES / 1024 / 1024} MB")
      rescue SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError => e
        # Refused, reset, unknown name or a bad certificate: a notice as for a bot that hangs.
        warn "Failed to reach the webhook of bot #{bot["id"]}: #{e.class}: #{e.message}"
        notice("Failed to respond")
      end

      def notice(text) = WebhookClient::Reply.new("200", "text/plain", text)

      # Only a 200 counts. A bot that replies later, through its messages URL, still answers the
      # webhook, often with an empty body labeled text/html. Nothing to post then.
      def publish(to, reply)
        return if reply.code != "200" || reply.body.b.strip.empty? || reply.content_type.empty?

        %w[text/plain text/html].include?(reply.content_type) ? post_text(to, reply.body) : post_file(to, reply)
      end

      # Cleaned like the text a bot posts itself.
      def post_text(to, text)
        content = Content.new(text.dup.force_encoding(Encoding::UTF_8)) { |sgid| Store::Users.mentioned_name(sgid) }
        return if content.empty?

        posted = Store::Messages.create(to.room_id, to.bot_id, to.key, content.html, content.text)
        announce(to, posted)
      rescue Campfire::Error
        raise SpinJobs::Permanent, "reply is not valid text"
      end

      def post_file(to, reply)
        staged = stage(reply)
        posted = Store::Messages.create_attachment(to.room_id, to.bot_id, to.key, staged)
        Media.prepare_thumbnail(posted.blob) if posted.created
        announce(to, posted)
      end

      def announce(to, posted)
        Cable::Live.message_created(to.room_id, posted.id, posted.created_at) if posted.created
      end

      def stage(reply)
        path = Road.temp_path("webhook")
        File.binwrite(path, reply.body)
        Store::Files.stage_path(path, filename: filename(reply.content_type), content_type: Store::Files.sniff(path))
      ensure
        Store::Files.delete_file(path)
      end

      # The JSON Rails sends. ActiveSupport escapes <, >, & and the two line separators.
      def payload(message, bot)
        room = "/rooms/#{message["room_id"]}"
        json = JSON.generate({
          "user" => {"id" => message["creator_id"].to_i, "name" => message["creator_name"].to_s},
          "room" => {"id" => message["room_id"].to_i, "name" => message["room_name"], "path" => "#{room}/#{bot["id"]}-#{bot["bot_token"]}/messages"},
          "message" => {"id" => message["id"].to_i, "body" => {"html" => message["html"].to_s, "plain" => plain(message, bot)},
                        "path" => "#{room}/@#{message["id"]}"}
        })
        json.gsub(/[<>&\u2028\u2029]/) { |char| format("\\u%04x", char.ord) }
      end

      # The text without the bot's own name.
      def plain(message, bot) = message["plain_text"].to_s.gsub("@#{bot["name"]}", "").gsub(/\A\p{Space}+|\p{Space}+\z/, "")

      # Rails names a bot's file "attachment" and its type's extension.
      def filename(content_type)
        extension = EXTENSIONS[content_type].to_s
        extension.empty? ? "attachment" : "attachment.#{extension}"
      end
    end
  end
end
