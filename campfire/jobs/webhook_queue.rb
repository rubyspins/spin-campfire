require "nokogiri"
require "spin_jobs"
require_relative "../store/database"
require_relative "../tokens"

module Campfire
  module Jobs
    # Which chat bots hear a message, from Rails' MessagesController#deliver_webhooks_to_bots.
    module WebhookQueue
      extend self

      BOT = 2
      ACTIVE = 0
      HANDLER = "webhook"
      ATTEMPTS = 3
      BOTS = Spinoff.from(:memberships).join(:users, id: :user_id).join(:rooms, id: { memberships: :room_id })
        .where(memberships: { room_id: Spinoff::ARG }, users: { role: BOT, status: ACTIVE })
        .where(Spinoff.from(:webhooks).where("webhooks.user_id = users.id").exists)
        .where(Spinoff.from(:users).where(id: Spinoff::ARG).exclude(role: BOT).exists)
        .exclude(rooms: { type: "" }).select(users: :id, rooms: :type).query

      def prepare
        SpinJobs.install(Store.db)
        Store.close
      end

      def enqueue(message_id, room_id, creator_id, html, direct = nil)
        targets = direct == true ? nil : mentioned(html)
        return if direct == false && targets.empty?

        rows = BOTS.all(Store.db, room_id, creator_id)
        return if rows.empty?

        bots = rows.map { |row| row["id"].to_i }
        bots &= targets || mentioned(html) unless rows.first["type"] == "Rooms::Direct"
        return if bots.empty?

        queue = SpinJobs::Queue.new(Store.db)
        bots.each { |bot| queue.enqueue("webhook-#{message_id}-#{bot}", HANDLER, "#{message_id}:#{bot}", max_attempts: ATTEMPTS) }
      end

      def mentioned(html)
        return [] unless html.include?("action-text-attachment")

        Nokogiri::HTML5.fragment(html).css("action-text-attachment").filter_map do |node|
          id = Tokens.mentioned_user(node["sgid"].to_s)
          id if id > 0
        end
      end
    end
  end
end
