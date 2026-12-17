# frozen_string_literal: true

require "openssl"
require "securerandom"
require_relative "database"
require_relative "rooms"
require_relative "settings"
require_relative "../ui/models"

module Campfire
  module Store
    # Chat bots: people with role 2, a key instead of a password, and an optional webhook.
    # From Rails' User::Bot.
    module Bots
      BOT = 2
      ACTIVE = 0
      TOKEN_CHARACTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

      # Like SecureRandom.alphanumeric(12), which Rails uses.
      def self.new_token
        token = +""
        SecureRandom.random_bytes(12).each_byte { |byte| token << TOKEN_CHARACTERS[byte % 62] }
        token
      end

      # Active bots by name, each with its webhook and the rooms it is in.
      def self.all
        bots = Store.rows("SELECT * FROM users WHERE role = ? AND status = ? ORDER BY LOWER(name), id", [BOT, ACTIVE]).map { |row| UI::Person.from(row) }
        bots.each do |bot|
          bot.webhook_url = webhook_url(bot.id)
          bot.rooms = Rooms.load_all(Store.rows(Rooms::MEMBERSHIPS + "AND r.type != 'Rooms::Direct' ORDER BY LOWER(r.name), r.id", [bot.id]))
        end
        bots
      end

      # The active bot with this id, or nil.
      def self.find(id)
        row = Store.row("SELECT * FROM users WHERE id = ? AND role = ? AND status = ?", [id, BOT, ACTIVE])
        return nil if row.nil?
        bot = UI::Person.from(row)
        bot.webhook_url = webhook_url(id)
        bot
      end

      def self.webhook_url(id)
        row = Store.row("SELECT url FROM webhooks WHERE user_id = ? ORDER BY id LIMIT 1", [id])
        row.nil? ? "" : row["url"].to_s
      end

      # A new bot joins every open room, as a new person does.
      def self.create(name, url)
        id = 0
        Store.db.transaction(immediate: true) do
          now = Store.now
          id = Store.db[:users].insert(name: name, role: BOT, status: ACTIVE, bot_token: new_token, created_at: now, updated_at: now)
          save_webhook(id, url, now)
          Rooms.join_open(id)
        end
        id
      end

      def self.update(id, name, url)
        Store.db.transaction(immediate: true) do
          now = Store.now
          Store.rows("UPDATE users SET name = ?, updated_at = ? WHERE id = ?", [name, now, id])
          save_webhook(id, url, now)
        end
      end

      def self.save_webhook(id, url, now)
        if url.empty?
          Store.rows("DELETE FROM webhooks WHERE user_id = ?", [id])
        elsif Store.rows("UPDATE webhooks SET url = ?, updated_at = ? WHERE user_id = ? RETURNING id", [url, now, id]).empty?
          Store.db[:webhooks].insert(user_id: id, url: url, created_at: now, updated_at: now)
        end
      end

      # Messages already sent with the old key stay.
      def self.new_key(id) = Store.rows("UPDATE users SET bot_token = ?, updated_at = ? WHERE id = ?", [new_token, Store.now, id])

      def self.remove(id)
        Store.rows("DELETE FROM webhooks WHERE user_id = ?", [id])
        Settings.deactivate(id)
      end

      # The bot a key ("id-token") belongs to, or 0. Only active bots have a key that works.
      def self.authenticate(key)
        dash = key.index("-")
        return 0 if dash.nil? || key.bytesize > 200
        id = key[0, dash].to_s
        token = key[dash + 1, key.length].to_s
        return 0 unless id.match?(/\A\d{1,18}\z/) && !token.empty?
        row = Store.row("SELECT id, bot_token FROM users WHERE id = ? AND role = ? AND status = ?", [id.to_i, BOT, ACTIVE])
        return 0 if row.nil?
        expected = row["bot_token"].to_s
        return 0 unless !expected.empty? && expected.bytesize == token.bytesize && OpenSSL.fixed_length_secure_compare(expected, token)
        row["id"].to_i
      end
    end
  end
end
