# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"
require "spin_jobs"
require_relative "../cable/live"
require_relative "../content"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/messages"
require_relative "../store/users"
require_relative "previews"
require_relative "push"
require_relative "webhook_queue"

module Campfire
  module Jobs
    # Posts a message to a chat bot's webhook and turns a 200 answer into the bot's reply,
    # from Rails' Webhook. The server's jobs process runs it (bin/campfire.rb).
    module Webhooks
      extend self

      TIMEOUT = 7
      MAX_REPLY_BYTES = 1024 * 1024
      # Rails' Mime symbols, which name the file a bot sends back.
      EXTENSIONS = {"image/png" => "png", "image/jpeg" => "jpeg", "image/gif" => "gif", "image/webp" => "webp",
                    "image/svg+xml" => "svg", "image/bmp" => "bmp", "application/pdf" => "pdf", "application/json" => "json",
                    "application/zip" => "zip", "text/csv" => "csv", "application/xml" => "xml", "audio/mpeg" => "mp3",
                    "audio/ogg" => "ogg", "video/mp4" => "mp4", "video/webm" => "webm"}.freeze

      @worker = nil
      @worker_pid = 0

      # Runs what is due, at most ten jobs, so the jobs process can stop between passes.
      # Push notifications (jobs/push.rb) and video and PDF stills (jobs/previews.rb) share the queue.
      def work
        current = worker
        10.times do
          outcome = current.work_once
          break if outcome == :idle || outcome == :busy
        end
      end

      def worker
        return @worker if @worker && @worker_pid == Process.pid
        registry = SpinJobs::Registry.new.register(WebhookQueue::HANDLER, Delivery.new)
        registry.register(PushQueue::HANDLER, PushDelivery.new)
        registry.register(PreviewQueue::HANDLER, Previews::Still.new)
        @worker_pid = Process.pid
        @worker = SpinJobs::Worker.new(SpinJobs::Queue.new(Store.db), registry, lease_ms: 30_000, poll_ms: 0)
      end

      # The JSON Rails sends. ActiveSupport escapes <, >, & and the two line separators.
      def payload(message, creator, room, bot)
        plain = message["plain_text"].to_s.gsub("@#{bot["name"]}", "").gsub(/\A\p{Space}+|\p{Space}+\z/, "")
        json = JSON.generate({
          "user" => {"id" => creator["id"].to_i, "name" => creator["name"].to_s},
          "room" => {"id" => room["id"].to_i, "name" => room["name"], "path" => "/rooms/#{room["id"]}/#{bot["id"]}-#{bot["bot_token"]}/messages"},
          "message" => {"id" => message["id"].to_i, "body" => {"html" => message["body"].to_s, "plain" => plain},
                        "path" => "/rooms/#{room["id"]}/@#{message["id"]}"}
        })
        json.gsub("<", "\\u003c").gsub(">", "\\u003e").gsub("&", "\\u0026").gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
      end

      # Rails names a bot's file "attachment" and its type's extension.
      def filename(content_type)
        extension = EXTENSIONS[content_type].to_s
        extension.empty? ? "attachment" : "attachment.#{extension}"
      end

      class TooLarge < StandardError; end

      # What a bot answered.
      class Reply
        attr_reader :code, :content_type, :body

        def initialize(code, content_type, body)
          @code = code
          @content_type = content_type
          @body = body
        end
      end

      # One job: one message to one bot.
      class Delivery
        def perform(job)
          ids = job.payload.split(":")
          message_id = ids[0].to_i
          bot_id = ids[1].to_i
          message = Store.row("SELECT m.id, m.room_id, m.creator_id, t.body, i.body AS plain_text FROM messages m " \
                              "LEFT JOIN action_text_rich_texts t ON t.record_type = 'Message' AND t.record_id = m.id AND t.name = 'body' " \
                              "LEFT JOIN message_search_index i ON i.rowid = m.id WHERE m.id = ?", [message_id])
          bot = Store.row("SELECT u.id, u.name, u.bot_token, w.url FROM users u JOIN webhooks w ON w.user_id = u.id " \
                          "WHERE u.id = ? AND u.role = ? AND u.status = ? ORDER BY w.id LIMIT 1",
                          [bot_id, WebhookQueue::BOT, WebhookQueue::ACTIVE])
          return if message.nil? || bot.nil?
          room = Store[:rooms].where(id: message["room_id"].to_i).select(:id, :name).first
          creator = Store[:users].where(id: message["creator_id"].to_i).select(:id, :name).first
          return if room.nil? || creator.nil?
          room_id = room["id"].to_i
          reply = nil
          begin
            reply = post(bot["url"].to_s, Webhooks.payload(message, creator, room, bot))
          rescue Net::OpenTimeout, Net::ReadTimeout
            answer(room_id, bot_id, message_id, "Failed to respond within #{TIMEOUT} seconds")
            return
          rescue TooLarge
            answer(room_id, bot_id, message_id, "Failed to respond with a file larger than #{MAX_REPLY_BYTES / 1024 / 1024} MB")
            return
          rescue SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError => e
            # Refused, reset, unknown name or a bad certificate: a reply as for a bot that hangs.
            warn "Failed to reach the webhook of bot #{bot_id}: #{e.class}: #{e.message}"
            answer(room_id, bot_id, message_id, "Failed to respond")
            return
          end
          # A bot that replies later, through its messages URL, still answers the webhook, often
          # with an empty body labeled text/html. Nothing to post then.
          return unless reply.code == "200" && !reply.body.b.strip.empty?
          if reply.content_type == "text/plain" || reply.content_type == "text/html"
            answer(room_id, bot_id, message_id, reply.body)
          elsif !reply.content_type.empty?
            attach(room_id, bot_id, message_id, reply)
          end
        end

        # Net::HTTP follows no redirect, and only a 200 counts. The whole answer has TIMEOUT
        # seconds, not each read.
        def post(url, json)
          uri = URI(url)
          http = Net::HTTP.new(uri.host, uri.port)
          http.use_ssl = uri.scheme == "https"
          http.open_timeout = TIMEOUT
          http.read_timeout = TIMEOUT
          http.write_timeout = TIMEOUT
          request = Net::HTTP::Post.new(uri.request_uri)
          request["content-type"] = "application/json"
          request.body = json
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          reply = nil
          http.start do |connection|
            connection.request(request) do |response|
              raise TooLarge if response["content-length"].to_i > MAX_REPLY_BYTES
              body = +""
              response.read_body do |chunk|
                body << chunk
                raise TooLarge if body.bytesize > MAX_REPLY_BYTES
                raise Net::ReadTimeout if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > TIMEOUT
              end
              reply = Reply.new(response.code.to_s, response.content_type.to_s.downcase, body)
            end
          end
          reply
        end

        # Cleaned like the text a bot posts itself.
        def answer(room_id, bot_id, message_id, text)
          content = Content.new(text.dup.force_encoding(Encoding::UTF_8)) { |sgid| Store::Users.mentioned_name(sgid) }
          return if content.empty?
          posted = Store::Messages.create(room_id, bot_id, "webhook-#{message_id}", content.html, content.text)
          Cable::Live.message_created(room_id, posted.id, posted.created_at) if posted.created
        rescue Campfire::Error
          raise SpinJobs::Permanent, "reply is not valid text"
        end

        def attach(room_id, bot_id, message_id, reply)
          path = Road.temp_path("webhook")
          File.binwrite(path, reply.body)
          staged = begin
            Store::Files.stage_path(path, filename: Webhooks.filename(reply.content_type), content_type: Store::Files.sniff(path))
          ensure
            File.delete(path) if File.exist?(path)
          end
          posted = nil
          begin
            meta = Media.analyze(staged.path, staged.content_type)
            posted = Store::Messages.create_attachment(room_id, bot_id, "webhook-#{message_id}", staged, meta)
          rescue StandardError
            Store::Files.discard(staged)
            raise
          end
          return unless posted.created
          Media.prepare_thumbnail(posted.blob) unless posted.blob.nil?
          Cable::Live.message_created(room_id, posted.id, posted.created_at)
        end
      end
    end
  end
end

# SpinJobs::Queue#claim's OR across pending and expired-lease rows makes SQLite materialize
# and sort every due pending job under BEGIN IMMEDIATE; two LIMIT 1 index seeks avoid it.
module SpinJobs
  class Queue
    NEXT_DUE = "SELECT id FROM (" \
               "SELECT id, run_at FROM (SELECT id, run_at FROM spin_jobs WHERE state = 'pending' AND run_at <= ? ORDER BY run_at, id LIMIT 1) " \
               "UNION ALL " \
               "SELECT id, run_at FROM (SELECT id, run_at FROM spin_jobs WHERE state = 'running' AND lease_until <= ? ORDER BY run_at, id LIMIT 1)" \
               ") ORDER BY run_at, id LIMIT 1"

    def claim(lease_ms)
      now = @clock.now_ms
      token = next_token(now)
      job = nil
      @db.transaction(immediate: true) do
        @db.write(
          "UPDATE spin_jobs SET state = 'failed', lease_token = NULL, lease_until = NULL, " \
          "last_error = 'lease expired after the last attempt', last_error_kind = 'lease expired after the last attempt', " \
          "updated_at = ? " \
          "WHERE state = 'running' AND lease_until <= ? AND attempts >= max_attempts",
          [now, now]
        )
        id = @db.single_value(NEXT_DUE, [now, now])
        unless id.nil?
          @db.write(
            "UPDATE spin_jobs SET state = 'running', attempts = attempts + 1, lease_token = ?, lease_until = ?, updated_at = ? " \
            "WHERE id = ?",
            [token, now + lease_ms, now, id]
          )
          @db.each_values("SELECT id, key, handler, payload, payload_version, attempts, correlation_id FROM spin_jobs WHERE id = ?", [id]) do |r|
            job = Job.new(r[0], r[1], r[2], r[3], r[4], r[5], token, r[6])
          end
        end
      end
      job
    end
  end
end
