require "securerandom"
require_relative "database"
require_relative "rooms"
require_relative "settings"
require_relative "../tokens"
require_relative "../ui/models"

module Campfire
  module Store
    # Chat bots: people with role 2, a key instead of a password, and an optional webhook.
    module Bots
      extend self

      TOKEN_CHARACTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
      ROOM = Spinoff.from(:messages).where(room_id: ARG)
      BEFORE = ROOM.where("(created_at, id) < (?, ?)", ARG, ARG).query
      AFTER = ROOM.where("(created_at, id) > (?, ?)", ARG, ARG).query

      def new_token
        token = +""
        SecureRandom.random_bytes(12).each_byte { |byte| token << TOKEN_CHARACTERS[byte % 62] }
        token
      end

      def all
        Users.by_name.where(role: UI::Person::BOT).all.map do |row|
          bot = UI::Person.from(row)
          bot.webhook_url = webhook_url(bot.id)
          bot.rooms = Rooms.all_for(bot.id, false)
          bot
        end
      end

      def find(id)
        row = Store[:users].where(id: id, role: UI::Person::BOT, status: UI::Person::ACTIVE).first or return nil

        bot = UI::Person.from(row)
        bot.webhook_url = webhook_url(id)
        bot
      end

      def webhook_url(id) = Store[:webhooks].where(user_id: id).order(:id).get(:url).to_s

      def create(name, url)
        Store.write do
          now = Store.now
          id = Store[:users].insert(name: name, role: UI::Person::BOT, status: UI::Person::ACTIVE, bot_token: new_token,
            created_at: now, updated_at: now)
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
        if url.empty? then webhook.delete
        elsif webhook.update(url: url, updated_at: now) == 0
          Store[:webhooks].insert(user_id: id, url: url, created_at: now, updated_at: now)
        end
      end

      def new_key(id) = Store[:users].where(id: id).update(bot_token: new_token, updated_at: Store.now)

      def remove(id)
        Store[:webhooks].where(user_id: id).delete
        Settings.deactivate(id)
      end

      def authenticate(key)
        id, token = key.split("-", 2)
        return 0 if token.to_s.empty? || key.bytesize > 200 || !id.match?(/\A\d{1,18}\z/)

        expected = Store[:users].where(id: id.to_i, role: UI::Person::BOT, status: UI::Person::ACTIVE).get(:bot_token).to_s
        !expected.empty? && Tokens.same?(expected, token) ? id.to_i : 0
      end

      def message_count(room_id) = Store[:messages].where(room_id: room_id).count
      def earlier?(message) = BEFORE.any?(Store.db, message.room.id, message.created_at, message.id)
      def later?(message) = AFTER.any?(Store.db, message.room.id, message.created_at, message.id)
      def boost(id) = Store[:boosts].where(id: id).select(:id, :message_id, :booster_id, :content, :created_at).first
    end
  end
end
