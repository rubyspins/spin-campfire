# frozen_string_literal: true

require_relative "database"

module Campfire
  module Store
    module Messages
      PAGE = 40
      SELECT = "SELECT m.id, m.room_id, m.client_message_id, m.created_at, u.id AS creator_id, u.name AS creator_name, t.body " \
               "FROM messages m JOIN users u ON u.id = m.creator_id " \
               "LEFT JOIN action_text_rich_texts t ON t.record_type = 'Message' AND t.record_id = m.id AND t.name = 'body' "

      def self.find(id) = Store.row(SELECT + "WHERE m.id = ?", [id])

      def self.last_page(room_id)
        Store.rows(SELECT + "WHERE m.room_id = ? ORDER BY m.created_at DESC, m.id DESC LIMIT ?", [room_id, PAGE]).reverse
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
        Store.rows(SELECT + "JOIN message_search_index idx ON idx.rowid = m.id JOIN memberships mm ON mm.room_id = m.room_id " \
                            "WHERE mm.user_id = ? AND idx.body MATCH ? ORDER BY idx.rowid DESC LIMIT 100", [user_id, terms]).reverse
      end
    end
  end
end
