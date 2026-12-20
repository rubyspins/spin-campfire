require_relative "database"
require_relative "files"
require_relative "message_rows"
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

      def find(id) = MessageRows.present(BY_ID.all(Store.db, id)).first

      # A message in a room the user is in, or nil.
      def find_for(user_id, id) = MessageRows.present(READABLE.all(Store.db, id, user_id)).first

      ROOM = FULL.where(messages: {room_id: ARG})
      FORWARD = ROOM.order(messages: %i[created_at id]).limit(PAGE)
      BACK = ROOM.reverse_order(messages: %i[created_at id]).limit(PAGE)
      LAST = BACK.query
      BEFORE = BACK.where("(messages.created_at, messages.id) < (?, ?)", ARG, ARG).query
      AFTER = FORWARD.where("(messages.created_at, messages.id) > (?, ?)", ARG, ARG).query
      CREATED = FORWARD.where("messages.created_at > ?", ARG).query
      UPDATED = BACK.where("messages.updated_at > ? AND messages.created_at <= ?", ARG, ARG).query

      def last_page(room_id) = MessageRows.present(LAST.all(Store.db, room_id).reverse)

      # The pages beside a message. The time and the id together are the position, so
      # messages with equal times are neither skipped nor repeated.
      def before(message) = MessageRows.present(rows_before(message))
      def after(message) = MessageRows.present(rows_after(message))

      # A message with a page on each side, or the last page when it isn't in the room.
      def around(room_id, id)
        message = id > 0 ? find(id) : nil
        return last_page(room_id) if message.nil? || message.room.id != room_id

        MessageRows.present(rows_before(message) + BY_ID.all(Store.db, id) + rows_after(message))
      end

      def rows_before(message) = BEFORE.all(Store.db, message.room.id, message.created_at, message.id).reverse
      def rows_after(message) = AFTER.all(Store.db, message.room.id, message.created_at, message.id)

      # What a page that was away since then missed, at most 40 of each kind.
      def created_since(room_id, time) = MessageRows.present(CREATED.all(Store.db, room_id, time))
      def updated_since(room_id, time) = MessageRows.present(UPDATED.all(Store.db, room_id, time, time).reverse)

      # A post this person already made here with this client_message_id: a retry.
      RETRY = Spinoff.from(:messages).where(room_id: ARG, creator_id: ARG, client_message_id: ARG).select(:id).query

      # blob: the attached file's, or nil.
      Posted = Struct.new(:id, :created, :created_at, :blob)

      # Triggers mark other members unread and touch the room in the same transaction.
      def create(room_id, creator_id, client_message_id, html, text, direct = nil)
        once(room_id, creator_id, client_message_id) do |now|
          id = insert(room_id, creator_id, client_message_id, html, text, now)
          enqueue(id, room_id, creator_id, html, direct)
          Posted.new(id, true, now, nil)
        end
      end

      # Creates a message with a staged file in one transaction. Discards the file on a retry
      # or an error, so nothing is orphaned.
      def create_attachment(room_id, creator_id, client_message_id, staged)
        metadata = Media.analyze(staged.path, staged.content_type)
        posted = once(room_id, creator_id, client_message_id) do |now|
          id = insert(room_id, creator_id, client_message_id, "", staged.filename, now)
          blob = Files.insert_blob(staged, metadata)
          Files.attach("Message", id, "attachment", blob.id)
          enqueue(id, room_id, creator_id, "")
          Posted.new(id, true, now, blob)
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

      private

      # What the block makes, in a transaction, or the message a retry already made.
      def once(room_id, creator_id, client_message_id)
        Store.write do
          existing_id = RETRY.get(Store.db, room_id, creator_id, client_message_id)
          existing_id.nil? ? yield(Store.now) : Posted.new(existing_id.to_i, false, "", nil)
        end
      end

      def insert(room_id, creator_id, client_id, html, text, now)
        id = Store[:messages].insert(room_id: room_id, creator_id: creator_id, client_message_id: client_id, created_at: now, updated_at: now)
        Store[:action_text_rich_texts].insert(name: "body", body: html, record_type: "Message", record_id: id, created_at: now, updated_at: now)
        Store[:message_search_index].insert(rowid: id, body: text)
        id
      end

      def enqueue(id, room_id, creator_id, html, direct = nil)
        Jobs::WebhookQueue.enqueue(id, room_id, creator_id, html, direct)
        Jobs::PushQueue.enqueue(id, room_id, creator_id, html)
      end
    end
  end
end
