# frozen_string_literal: true

require "nokogiri"
require "spin_jobs"
require_relative "../store/database"
require_relative "../tokens"

module Campfire
  module Jobs
    # Which chat bots hear a message, from Rails' MessagesController#deliver_webhooks_to_bots.
    # jobs/webhooks.rb delivers.
    module WebhookQueue
      extend self

      BOT = 2
      ACTIVE = 0
      HANDLER = "webhook"
      ATTEMPTS = 3 # repeated only when the bot could not be reached, so it never answers twice
      BOTS = "SELECT u.id, r.type FROM memberships m JOIN users u ON u.id = m.user_id " \
             "JOIN rooms r ON r.id = m.room_id JOIN users author ON author.id = ? " \
             "WHERE m.room_id = ? AND u.role = #{BOT} AND u.status = #{ACTIVE} AND author.role != #{BOT} AND r.type != '' " \
             "AND EXISTS (SELECT 1 FROM webhooks w WHERE w.user_id = u.id)"

      # Creates the queue's tables. Safe on every start and on a Rails database.
      def prepare
        SpinJobs.install(Store.db)
        Store.close
      end

      # Call it inside the transaction that makes the message, so the job commits with it.
      # A bot's own message calls no bot, so bots can't answer each other forever. In a
      # direct room every bot in it hears the message, elsewhere only the bots it mentions.
      def enqueue(message_id, room_id, creator_id, html, direct = nil)
        targets = direct == true ? nil : mentioned(html)
        return if direct == false && targets.empty?
        rows = Store.rows(BOTS, [creator_id, room_id])
        return if rows.empty?
        bots = rows.map { |row| row["id"].to_i }
        unless rows.first["type"] == "Rooms::Direct"
          targets ||= mentioned(html)
          bots &= targets
        end
        return if bots.empty?
        queue = SpinJobs::Queue.new(Store.db)
        bots.each { |bot| queue.enqueue("webhook-#{message_id}-#{bot}", HANDLER, "#{message_id}:#{bot}", max_attempts: ATTEMPTS) }
      end

      def mentioned(html)
        return [] unless html.include?("action-text-attachment")
        ids = []
        Nokogiri::HTML5.fragment(html).css("action-text-attachment").each do |node|
          id = Tokens.mentioned_user(node["sgid"].to_s)
          ids << id if id > 0
        end
        ids
      end
    end
  end
end
