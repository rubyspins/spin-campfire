# frozen_string_literal: true

require "json"
require_relative "database"
require_relative "files"
require_relative "rooms"
require_relative "../media"
require_relative "../ui/models"

module Campfire
  module Store
    module Messages
      PAGE = 40
      SELECT = "SELECT m.id, m.room_id, m.creator_id, m.client_message_id, m.created_at, m.updated_at, t.body, i.body AS plain_text " \
               "FROM messages m LEFT JOIN message_search_index i ON i.rowid = m.id " \
               "LEFT JOIN action_text_rich_texts t ON t.record_type = 'Message' AND t.record_id = m.id AND t.name = 'body' "

      def self.find(id) = present(Store.rows(SELECT + "WHERE m.id = ?", [id])).first

      # A message in a room the user is in, or nil.
      def self.find_for(user_id, id)
        present(Store.rows(SELECT + "WHERE m.id = ? AND m.room_id IN (SELECT room_id FROM memberships WHERE user_id = ?)", [id, user_id])).first
      end

      def self.last_page(room_id)
        present(Store.rows(SELECT + "WHERE m.room_id = ? ORDER BY m.created_at DESC, m.id DESC LIMIT ?", [room_id, PAGE]).reverse)
      end

      # The pages beside a message. The time and the id together are the position, so
      # messages with equal times are neither skipped nor repeated.
      def self.before(message) = present(rows_before(message))
      def self.after(message) = present(rows_after(message))

      # A message with a page on each side, or the last page when it isn't in the room.
      def self.around(room_id, id)
        message = id > 0 ? find(id) : nil
        return last_page(room_id) if message.nil? || message.room.id != room_id
        present(rows_before(message) + Store.rows(SELECT + "WHERE m.id = ?", [id]) + rows_after(message))
      end

      def self.rows_before(message)
        Store.rows(SELECT + "WHERE m.room_id = ? AND (m.created_at, m.id) < (?, ?) ORDER BY m.created_at DESC, m.id DESC LIMIT ?",
          [message.room.id, message.created_at, message.id, PAGE]).reverse
      end

      def self.rows_after(message)
        Store.rows(SELECT + "WHERE m.room_id = ? AND (m.created_at, m.id) > (?, ?) ORDER BY m.created_at, m.id LIMIT ?",
          [message.room.id, message.created_at, message.id, PAGE])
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
        Rooms.load_all(Store.rows("SELECT * FROM rooms WHERE id IN (SELECT room_id FROM messages WHERE id IN (#{ids}))", [])).each { |room| rooms[room.id] = room }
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
        Files.attachments_for_messages(messages.map(&:id), Media.thumb_digest).each do |row|
          message = by_id.fetch(row["message_id"].to_i)
          meta = Files.parse_metadata(row["metadata"])
          width = meta["width"].to_i
          height = meta["height"].to_i
          ct = row["content_type"].to_s
          preview = row["has_thumb"].to_i == 1 ||
            (Media.image_type?(ct) && width > 0 && height > 0 && Media.dimensions_allowed?(width, height) && meta["preview"] != false)
          message.attachment = UI::Attachment.new(id: row["attachment_id"].to_i, filename: row["filename"].to_s,
            content_type: ct, width: width, height: height, preview: preview)
        end
        messages
      end

      Posted = Struct.new(:id, :created)
      PostedAttachment = Struct.new(:id, :created, :blob)

      # Triggers mark other members unread and touch the room in the same transaction. A
      # repeated client_message_id is a retry: it answers with the message already made.
      def self.create(room_id, creator_id, client_message_id, html, text)
        id = 0
        created = false
        Store.db.transaction(immediate: true) do
          now = Store.now
          row = Store.row("SELECT id FROM messages WHERE room_id = ? AND creator_id = ? AND client_message_id = ?", [room_id, creator_id, client_message_id])
          id = row["id"].to_i unless row.nil?
          next unless row.nil?
          created = true
          id = Store.db[:messages].insert(room_id: room_id, creator_id: creator_id, client_message_id: client_message_id, created_at: now, updated_at: now)
          Store.db[:action_text_rich_texts].insert(name: "body", body: html, record_type: "Message", record_id: id, created_at: now, updated_at: now)
          Store.db[:message_search_index].insert(rowid: id, body: text)
        end
        Posted.new(id, created)
      end

      # Creates a message with an attached file in one transaction. Discards the staged
      # file on retry (duplicate client_message_id) or error so nothing is orphaned.
      def self.create_attachment(room_id, creator_id, client_message_id, staged, metadata)
        id = 0
        created = false
        blob_id = 0
        metadata_json = JSON.generate(metadata)
        Store.db.transaction(immediate: true) do
          now = Store.now
          row = Store.row("SELECT id FROM messages WHERE room_id = ? AND creator_id = ? AND client_message_id = ?", [room_id, creator_id, client_message_id])
          id = row["id"].to_i unless row.nil?
          next unless row.nil?
          created = true
          id = Store.db[:messages].insert(room_id: room_id, creator_id: creator_id, client_message_id: client_message_id, created_at: now, updated_at: now)
          Store.db[:action_text_rich_texts].insert(name: "body", body: "", record_type: "Message", record_id: id, created_at: now, updated_at: now)
          Store.db[:message_search_index].insert(rowid: id, body: staged.filename)
          blob_id = Files.insert_blob(staged, metadata_json)
          Files.attach("Message", id, "attachment", blob_id)
        end
        unless created
          Files.discard(staged)
          return PostedAttachment.new(id, false, nil)
        end
        blob = Files::Blob.new(blob_id, staged.key, staged.filename, staged.content_type, staged.byte_size, staged.checksum, metadata, staged.path)
        PostedAttachment.new(id, true, blob)
      rescue StandardError
        Files.discard(staged)
        raise
      end

      def self.update(id, html, text)
        now = Store.now
        Store.db.transaction(immediate: true) do
          Store.db[:messages].where(id: id).update(updated_at: now)
          Store.db[:action_text_rich_texts].where(record_type: "Message", record_id: id, name: "body").update(body: html, updated_at: now)
          Store.db[:message_search_index].where(rowid: id).update(body: text)
        end
      end

      # Triggers remove the boosts, the text, the search entry and the attachment row.
      # Blobs, variants and files on disk are purged after the commit.
      def self.delete(id, room_id)
        blob_ids = []
        Store.db.transaction(immediate: true) do
          blob_ids = Files.blob_ids_for_messages([id])
          Store.db[:messages].where(id: id).delete
          Store.db[:rooms].where(id: room_id).update(updated_at: Store.now)
        end
        Files.purge_blobs(blob_ids) unless blob_ids.empty?
      end

      # A trigger touches the message when a boost is added.
      def self.boost(message_id, booster_id, content)
        now = Store.now
        Store.db[:boosts].insert(message_id: message_id, booster_id: booster_id, content: content, created_at: now, updated_at: now)
      end

      def self.unboost(message_id, id)
        Store.db.transaction(immediate: true) do
          Store.db[:boosts].where(id: id, message_id: message_id).delete
          Store.db[:messages].where(id: message_id).update(updated_at: Store.now)
        end
      end

      MAX_WORDS = 32

      # The words of a query, without punctuation.
      def self.words(query) = query.scan(/[[:word:]]+/).first(MAX_WORDS)

      # Each word is quoted, so AND, OR and NEAR are searched for instead of obeyed.
      def self.match_terms(query) = words(query).map { |word| %("#{word}") }.join(" ")

      def self.search(user_id, query)
        terms = match_terms(query)
        return [] if terms.empty?
        present(Store.rows(SELECT + "WHERE m.id IN (SELECT idx.rowid FROM message_search_index idx JOIN messages found ON found.id = idx.rowid " \
                                    "JOIN memberships mm ON mm.room_id = found.room_id WHERE mm.user_id = ? AND idx.body MATCH ? " \
                                    "ORDER BY idx.rowid DESC LIMIT 100) ORDER BY m.id", [user_id, terms]))
      end

      # A trigger keeps each person's last ten.
      def self.record_search(user_id, query)
        now = Store.now
        Store.db.transaction(immediate: true) do
          touched = Store.db[:searches].where(user_id: user_id, query: query).update(updated_at: now)
          Store.db[:searches].insert(user_id: user_id, query: query, created_at: now, updated_at: now) if touched == 0
        end
      end

      def self.recent_searches(user_id)
        Store.rows("SELECT query FROM searches WHERE user_id = ? ORDER BY updated_at DESC, id DESC LIMIT 10", [user_id]).map { |row| row["query"].to_s }
      end

      def self.clear_searches(user_id) = Store.db[:searches].where(user_id: user_id).delete
    end
  end
end
