require "json"
require_relative "database"
require_relative "files"
require_relative "rooms"
require_relative "../jobs/push_queue"
require_relative "../jobs/webhook_queue"
require_relative "../media"
require_relative "../ui/models"

module Campfire
  module Store
    module Messages
      extend self

      PAGE = 40
      FULL = Spinoff.from(:messages).left_join(:message_search_index, rowid: :id)
        .left_join(:action_text_rich_texts, record_id: {messages: :id}, record_type: Spinoff.lit("'Message'"), name: Spinoff.lit("'body'"))
        .select(messages: %i[id room_id creator_id client_message_id created_at updated_at],
          action_text_rich_texts: :body, message_search_index: {body: :plain_text})
      BY_ID = FULL.where(messages: {id: ARG}).query
      READABLE = FULL.where(messages: {id: ARG, room_id: Spinoff.from(:memberships).where(user_id: ARG).select(:room_id)}).query

      def find(id) = present(BY_ID.all(Store.db, id)).first

      # A message in a room the user is in, or nil.
      def find_for(user_id, id) = present(READABLE.all(Store.db, id, user_id)).first

      ROOM = FULL.where(messages: {room_id: ARG})
      FORWARD = ROOM.order(messages: %i[created_at id]).limit(PAGE)
      BACK = ROOM.reverse_order(messages: %i[created_at id]).limit(PAGE)
      LAST = BACK.query
      BEFORE = BACK.where("(messages.created_at, messages.id) < (?, ?)", ARG, ARG).query
      AFTER = FORWARD.where("(messages.created_at, messages.id) > (?, ?)", ARG, ARG).query
      CREATED = FORWARD.where("messages.created_at > ?", ARG).query
      UPDATED = BACK.where("messages.updated_at > ? AND messages.created_at <= ?", ARG, ARG).query

      def last_page(room_id) = present(LAST.all(Store.db, room_id).reverse)

      # The pages beside a message. The time and the id together are the position, so
      # messages with equal times are neither skipped nor repeated.
      def before(message) = present(rows_before(message))
      def after(message) = present(rows_after(message))

      # A message with a page on each side, or the last page when it isn't in the room.
      def around(room_id, id)
        message = id > 0 ? find(id) : nil
        return last_page(room_id) if message.nil? || message.room.id != room_id

        present(rows_before(message) + BY_ID.all(Store.db, id) + rows_after(message))
      end

      def rows_before(message) = BEFORE.all(Store.db, message.room.id, message.created_at, message.id).reverse
      def rows_after(message) = AFTER.all(Store.db, message.room.id, message.created_at, message.id)

      # What a page that was away since then missed, at most 40 of each kind.
      def created_since(room_id, time) = present(CREATED.all(Store.db, room_id, time))
      def updated_since(room_id, time) = present(UPDATED.all(Store.db, room_id, time, time).reverse)

      BOOSTS = Spinoff.from(:boosts).where(Store.among("message_id")).order(:created_at, :id).select(:id, :message_id, :booster_id, :content).query
      THESE = Spinoff.from(:messages).where(Store.among("id"))
      PEOPLE = Spinoff.from(:users).where(
        id: THESE.select(:creator_id).union(Spinoff.from(:boosts).where(Store.among("message_id")).select(:booster_id))
      ).query
      ROOMS = Spinoff.from(:rooms).where(id: THESE.select(:room_id)).query

      # Rows as messages, with their people, rooms and boosts loaded in a few queries.
      def present(rows)
        return [] if rows.empty?

        ids = Store.id_list(rows.map { |row| row["id"] })
        people = PEOPLE.all(Store.db, ids, ids).to_h { |row| [row["id"].to_i, UI::Person.from(row)] }
        rooms = Rooms.load_all(ROOMS.all(Store.db, ids)).to_h { |room| [room.id, room] }
        messages = rows.map do |row|
          UI::Message.new(id: row["id"].to_i, client_message_id: row["client_message_id"].to_s, body: row["body"].to_s, plain_text: row["plain_text"].to_s,
            created_at: row["created_at"].to_s, updated_at: row["updated_at"].to_s,
            creator: people[row["creator_id"].to_i] || UI::Person.new, room: rooms.fetch(row["room_id"].to_i))
        end
        by_id = messages.to_h { |message| [message.id, message] }
        BOOSTS.each(Store.db, ids) { |row| add_boost(by_id, row, people) }
        add_attachments(by_id, ids)
        messages
      end

      def add_boost(by_id, row, people)
        message = by_id.fetch(row["message_id"].to_i)
        message.boosts << UI::Boost.new(id: row["id"].to_i, message_id: message.id, content: row["content"].to_s,
          booster: people.fetch(row["booster_id"].to_i))
      end

      def add_attachments(by_id, ids)
        rows = Files.attachments_for_messages(ids)
        with_thumb = Files.with_variant(rows.map { |row| row["id"] }, Media.thumb_digest)
        rows.each do |row|
          by_id.fetch(row["message_id"].to_i).attachment = attachment(row, with_thumb.include?(row["id"].to_i))
        end
      end

      def attachment(row, thumb)
        meta = Files.parse_metadata(row["metadata"])
        type = row["content_type"].to_s
        width = meta["width"].to_i
        height = meta["height"].to_i
        UI::Attachment.new(id: row["attachment_id"].to_i, filename: row["filename"].to_s, content_type: type, width: width, height: height,
          preview: thumb || (meta["preview"] != false && Media.image_type?(type) && measured?(width, height)))
      end

      def measured?(width, height) = width > 0 && height > 0 && Media.dimensions_allowed?(width, height)

      # A post this person already made here with this client_message_id: a retry.
      RETRY = Spinoff.from(:messages).where(room_id: ARG, creator_id: ARG, client_message_id: ARG).select(:id).query

      Posted = Struct.new(:id, :created, :created_at)
      PostedAttachment = Struct.new(:id, :created, :blob, :created_at)

      def insert(room_id, creator_id, client_id, html, text, now)
        id = Store[:messages].insert(room_id: room_id, creator_id: creator_id, client_message_id: client_id, created_at: now, updated_at: now)
        Store[:action_text_rich_texts].insert(name: "body", body: html, record_type: "Message", record_id: id, created_at: now, updated_at: now)
        Store[:message_search_index].insert(rowid: id, body: text)
        id
      end

      # Triggers mark other members unread and touch the room in the same transaction. A
      # repeated client_message_id is a retry: it answers with the message already made.
      def create(room_id, creator_id, client_message_id, html, text, direct = nil)
        Store.write do
          existing_id = RETRY.get(Store.db, room_id, creator_id, client_message_id)
          next Posted.new(existing_id.to_i, false, "") unless existing_id.nil?

          now = Store.now
          id = insert(room_id, creator_id, client_message_id, html, text, now)
          Jobs::WebhookQueue.enqueue(id, room_id, creator_id, html, direct)
          Jobs::PushQueue.enqueue(id, room_id, creator_id, html)
          Posted.new(id, true, now)
        end
      end

      # Creates a message with an attached file in one transaction. Discards the staged
      # file on retry (duplicate client_message_id) or error so nothing is orphaned.
      def create_attachment(room_id, creator_id, client_message_id, staged, metadata)
        posted = Store.write do
          existing_id = RETRY.get(Store.db, room_id, creator_id, client_message_id)
          next PostedAttachment.new(existing_id.to_i, false, nil, "") unless existing_id.nil?

          now = Store.now
          id = insert(room_id, creator_id, client_message_id, "", staged.filename, now)
          blob = Files.insert_blob(staged, metadata)
          Files.attach("Message", id, "attachment", blob.id)
          Jobs::WebhookQueue.enqueue(id, room_id, creator_id, "")
          Jobs::PushQueue.enqueue(id, room_id, creator_id, "")
          PostedAttachment.new(id, true, blob, now)
        end
        Files.discard(staged) unless posted.created
        posted
      rescue StandardError
        Files.discard(staged)
        raise
      end

      def update(id, html, text)
        now = Store.now
        Store.write do
          Store[:messages].where(id: id).update(updated_at: now)
          Store[:action_text_rich_texts].where(record_type: "Message", record_id: id, name: "body").update(body: html, updated_at: now)
          Store[:message_search_index].where(rowid: id).update(body: text)
        end
      end

      # Triggers remove the boosts, the text, the search entry and the attachment row.
      # Blobs, variants and files on disk are purged after the commit.
      def delete(id, room_id)
        blob_ids = Store.write do
          ids = Files.blob_ids_for_messages([id])
          Store[:messages].where(id: id).delete
          Store[:rooms].where(id: room_id).update(updated_at: Store.now)
          ids
        end
        Files.purge_blobs(blob_ids)
      end

      # A trigger touches the message when a boost is added.
      def boost(message_id, booster_id, content)
        now = Store.now
        Store[:boosts].insert(message_id: message_id, booster_id: booster_id, content: content, created_at: now, updated_at: now)
      end

      def unboost(message_id, id)
        Store.write do
          Store[:boosts].where(id: id, message_id: message_id).delete
          Store[:messages].where(id: message_id).update(updated_at: Store.now)
        end
      end

      MAX_WORDS = 32

      # The words of a query, without punctuation.
      def words(query) = query.scan(/[[:word:]]+/).first(MAX_WORDS)

      # Each word is quoted, so AND, OR and NEAR are searched for instead of obeyed.
      def match_terms(query) = words(query).map { |word| %("#{word}") }.join(" ")

      # The newest 100 matches by id, oldest first, as Rails Campfire has since edaab3e: SQLite reads them
      # off the index instead of sorting every match by time.
      def search(user_id, query)
        terms = match_terms(query)
        return [] if terms.empty?

        present(FOUND.all(Store.db, user_id, terms))
      end

      FOUND = FULL.where(
        messages: {id: Spinoff.from(:message_search_index).join(:messages, id: :rowid).join(:memberships, room_id: :room_id)
          .where(memberships: {user_id: ARG}).where("message_search_index.body MATCH ?", ARG)
          .reverse_order(message_search_index: :rowid).limit(100).select(message_search_index: :rowid)}
      ).order(messages: :id).query

      # A trigger keeps each person's last ten.
      def record_search(user_id, query)
        now = Store.now
        Store.write do
          touched = Store[:searches].where(user_id: user_id, query: query).update(updated_at: now)
          Store[:searches].insert(user_id: user_id, query: query, created_at: now, updated_at: now) if touched == 0
        end
      end

      def recent_searches(user_id)
        Store[:searches].where(user_id: user_id).reverse_order(:updated_at, :id).limit(10).select_map(:query).map(&:to_s)
      end

      def clear_searches(user_id) = Store[:searches].where(user_id: user_id).delete
    end
  end
end
