# frozen_string_literal: true

require_relative "database"
require_relative "rooms"
require_relative "../ui/models"

module Campfire
  module Store
    module Messages
      PAGE = 40
      SELECT = "SELECT m.id, m.room_id, m.creator_id, m.client_message_id, m.created_at, m.updated_at, t.body, i.body AS plain_text " \
               "FROM messages m LEFT JOIN message_search_index i ON i.rowid = m.id " \
               "LEFT JOIN action_text_rich_texts t ON t.record_type = 'Message' AND t.record_id = m.id AND t.name = 'body' "

      def self.find(id) = present(Store.rows(SELECT + "WHERE m.id = ?", [id])).first

      def self.last_page(room_id)
        present(Store.rows(SELECT + "WHERE m.room_id = ? ORDER BY m.created_at DESC, m.id DESC LIMIT ?", [room_id, PAGE]).reverse)
      end

      # What a page that was away since then missed, at most 40 of each kind.
      def self.created_since(room_id, time)
        present(Store.rows(SELECT + "WHERE m.room_id = ? AND m.created_at > ? ORDER BY m.created_at, m.id LIMIT ?", [room_id, time, PAGE]))
      end

      def self.updated_since(room_id, time)
        present(Store.rows(SELECT + "WHERE m.room_id = ? AND m.updated_at > ? AND m.created_at <= ? ORDER BY m.created_at DESC, m.id DESC LIMIT ?",
          [room_id, time, time, PAGE]).reverse)
      end

      # Rows as messages, with their people, rooms and boosts loaded in a few queries.
      def self.present(rows)
        return [] if rows.empty?
        ids = rows.map { |row| row["id"].to_i }.join(",")
        people = {}
        Store.rows("SELECT * FROM users WHERE id IN (SELECT creator_id FROM messages WHERE id IN (#{ids}) " \
                   "UNION SELECT booster_id FROM boosts WHERE message_id IN (#{ids}))", []).each { |row| people[row["id"].to_i] = UI::Person.from(row) }
        rooms = {}
        Store.rows("SELECT * FROM rooms WHERE id IN (SELECT room_id FROM messages WHERE id IN (#{ids}))", []).each do |row|
          room = UI::Room.from(row)
          room.users = Rooms.users(room.id) if room.direct?
          rooms[room.id] = room
        end
        messages = rows.map do |row|
          UI::Message.new(id: row["id"].to_i, client_message_id: row["client_message_id"].to_s, body: row["body"].to_s, plain_text: row["plain_text"].to_s,
            created_at: row["created_at"].to_s, updated_at: row["updated_at"].to_s,
            creator: people.fetch(row["creator_id"].to_i), room: rooms.fetch(row["room_id"].to_i))
        end
        by_id = {}
        messages.each { |message| by_id[message.id] = message }
        Store.rows("SELECT id, message_id, booster_id, content FROM boosts WHERE message_id IN (#{ids}) ORDER BY created_at, id", []).each do |row|
          message = by_id.fetch(row["message_id"].to_i)
          message.boosts << UI::Boost.new(id: row["id"].to_i, message_id: message.id, content: row["content"].to_s, booster: people.fetch(row["booster_id"].to_i))
        end
        messages
      end

      # Triggers mark other members unread and touch the room in the same transaction.
      def self.create(room_id, creator_id, client_message_id, html, text)
        now = Store.now
        id = 0
        Store.db.transaction do
          id = Store.db[:messages].insert(room_id: room_id, creator_id: creator_id, client_message_id: client_message_id, created_at: now, updated_at: now)
          Store.db[:action_text_rich_texts].insert(name: "body", body: html, record_type: "Message", record_id: id, created_at: now, updated_at: now)
          Store.db[:message_search_index].insert(rowid: id, body: text)
        end
        id
      end

      # Each word is quoted, so AND, OR and NEAR are searched for instead of obeyed.
      def self.match_terms(query) = query.split.map { |word| %("#{word.gsub('"', '""')}") }.join(" ")

      def self.search(user_id, query)
        terms = match_terms(query)
        return [] if terms.empty?
        present(Store.rows(SELECT + "WHERE m.id IN (SELECT idx.rowid FROM message_search_index idx JOIN messages found ON found.id = idx.rowid " \
                                    "JOIN memberships mm ON mm.room_id = found.room_id WHERE mm.user_id = ? AND idx.body MATCH ? " \
                                    "ORDER BY idx.rowid DESC LIMIT 100) ORDER BY m.id", [user_id, terms]))
      end
    end
  end
end
