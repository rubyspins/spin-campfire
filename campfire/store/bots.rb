require "securerandom"
require_relative "database"
require_relative "rooms"
require_relative "settings"
require_relative "../tokens"
require_relative "../ui/models"

module Campfire
  module Store
    # Chat bots: people with role 2, a key instead of a password, and an optional webhook.
    # From Rails' User::Bot.
    module Bots
      extend self

      BOT = 2
      ACTIVE = 0
      TOKEN_CHARACTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

      # Like SecureRandom.alphanumeric(12), which Rails uses.
      def new_token
        token = +""
        SecureRandom.random_bytes(12).each_byte { |byte| token << TOKEN_CHARACTERS[byte % 62] }
        token
      end

      # Active bots by name, each with its webhook and the rooms it is in.
      def all
        bots = Users.by_name.where(role: BOT).all.map { |row| UI::Person.from(row) }
        bots.each do |bot|
          bot.webhook_url = webhook_url(bot.id)
          bot.rooms = Rooms.load_all(Store.rows(Rooms::MEMBERSHIPS + "AND r.type != 'Rooms::Direct' ORDER BY LOWER(r.name), r.id", [bot.id]))
        end
        bots
      end

      # The active bot with this id, or nil.
      def find(id)
        row = Store[:users].where(id: id, role: BOT, status: ACTIVE).first
        return nil if row.nil?

        bot = UI::Person.from(row)
        bot.webhook_url = webhook_url(id)
        bot
      end

      def webhook_url(id)
        Store[:webhooks].where(user_id: id).order(:id).get(:url).to_s
      end

      # A new bot joins every open room, as a new person does.
      def create(name, url)
        Store.write do
          now = Store.now
          id = Store[:users].insert(name: name, role: BOT, status: ACTIVE, bot_token: new_token, created_at: now, updated_at: now)
          save_webhook(id, url, now)
          Rooms.join_open(id)
          id
        end
      end

      def update(id, name, url)
        Store.write do
          now = Store.now
          Store[:users].where(id: id).update(name: name, updated_at: now)
          save_webhook(id, url, now)
        end
      end

      def save_webhook(id, url, now)
        webhook = Store[:webhooks].where(user_id: id)
        if url.empty?
          webhook.delete
        elsif webhook.update(url: url, updated_at: now) == 0
          Store[:webhooks].insert(user_id: id, url: url, created_at: now, updated_at: now)
        end
      end

      # Messages already sent with the old key stay.
      def new_key(id) = Store[:users].where(id: id).update(bot_token: new_token, updated_at: Store.now)

      def remove(id)
        Store[:webhooks].where(user_id: id).delete
        Settings.deactivate(id)
      end

      # The bot a key ("id-token") belongs to, or 0. Only active bots have a key that works.
      def authenticate(key)
        id, token = key.split("-", 2)
        return 0 if token.to_s.empty? || key.bytesize > 200 || !id.match?(/\A\d{1,18}\z/)

        expected = Store[:users].where(id: id.to_i, role: BOT, status: ACTIVE).get(:bot_token).to_s
        !expected.empty? && Tokens.same?(expected, token) ? id.to_i : 0
      end

      # For the bot API's paging headers.
      def message_count(room_id) = Store[:messages].where(room_id: room_id).count

      def earlier?(message)
        !Store.row("SELECT 1 AS found FROM messages WHERE room_id = ? AND (created_at, id) < (?, ?) LIMIT 1",
          [message.room.id, message.created_at, message.id]).nil?
      end

      def later?(message)
        !Store.row("SELECT 1 AS found FROM messages WHERE room_id = ? AND (created_at, id) > (?, ?) LIMIT 1",
          [message.room.id, message.created_at, message.id]).nil?
      end

      def boost(id) = Store[:boosts].where(id: id).select(:id, :message_id, :booster_id, :content, :created_at).first
    end
  end
end
