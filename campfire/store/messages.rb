require_relative "database"
require_relative "files"
require_relative "message_rows"
require_relative "read_cache"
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
      ROOM = FULL.where(messages: {room_id: ARG})
      FORWARD = ROOM.order(messages: %i[created_at id]).limit(PAGE)
      BACK = ROOM.reverse_order(messages: %i[created_at id]).limit(PAGE)
      LAST = BACK.query
      BEFORE = BACK.where("(messages.created_at, messages.id) < (?, ?)", ARG, ARG).query
      AFTER = FORWARD.where("(messages.created_at, messages.id) > (?, ?)", ARG, ARG).query
      CREATED = FORWARD.where("messages.created_at > ?", ARG).query
      UPDATED = BACK.where("messages.updated_at > ? AND messages.created_at <= ?", ARG, ARG).query
      RETRY = Spinoff.from(:messages).where(room_id: ARG, creator_id: ARG, client_message_id: ARG).select(:id).query
      BY_IDS = FULL.where(Store.among("messages.id")).query
      ROOM_IDS = Spinoff.from(:messages).where(room_id: ARG).select(:id)
      LAST_IDS = ROOM_IDS.reverse_order(:created_at, :id).limit(PAGE).query
      BEFORE_IDS = ROOM_IDS.where("(created_at, id) < (?, ?)", ARG, ARG).reverse_order(:created_at, :id).limit(PAGE).query
      AFTER_IDS = ROOM_IDS.where("(created_at, id) > (?, ?)", ARG, ARG).order(:created_at, :id).limit(PAGE).query
      ANCHOR = Spinoff.from(:messages).where(id: ARG, room_id: ARG).select(:id, :created_at).query

      Posted = Struct.new(:id, :created, :created_at, :blob)

      def find(id) = MessageRows.present(BY_ID.all(Store.db, id)).first
      def find_for(user_id, id) = MessageRows.present(READABLE.all(Store.db, id, user_id)).first
      def by_ids(ids) = ids.empty? ? {} : MessageRows.present(BY_IDS.all(Store.db, Store.id_list(ids))).to_h { |msg| [msg.id, msg] }
      def last_page(room_id) = MessageRows.present(LAST.all(Store.db, room_id).reverse)
      def before(message) = MessageRows.present(rows_before(message))
      def after(message) = MessageRows.present(rows_after(message))
      def rows_before(message) = BEFORE.all(Store.db, message.room.id, message.created_at, message.id).reverse
      def rows_after(message) = AFTER.all(Store.db, message.room.id, message.created_at, message.id)
      def created_since(room_id, time) = MessageRows.present(CREATED.all(Store.db, room_id, time))
      def updated_since(room_id, time) = MessageRows.present(UPDATED.all(Store.db, room_id, time, time).reverse)

      def last_page_ids(room_id)
        ReadCache.fetch("ml:#{room_id}") { LAST_IDS.select_map(Store.db, room_id).map(&:to_i).reverse }
      end

      def around_ids(room_id, id)
        return last_page_ids(room_id) if id <= 0

        ReadCache.fetch("ma:#{room_id}:#{id}") do
          row = ANCHOR.first(Store.db, id, room_id)
          next last_page_ids(room_id) if row.nil?

          created = row["created_at"].to_s
          before = BEFORE_IDS.select_map(Store.db, room_id, created, id).map(&:to_i).reverse
          after = AFTER_IDS.select_map(Store.db, room_id, created, id).map(&:to_i)
          before + [id] + after
        end
      end

      def before_ids(room_id, anchor_id)
        ReadCache.fetch("mb:#{room_id}:#{anchor_id}") do
          row = ANCHOR.first(Store.db, anchor_id, room_id)
          row.nil? ? nil : BEFORE_IDS.select_map(Store.db, room_id, row["created_at"].to_s, anchor_id).map(&:to_i).reverse
        end
      end

      def after_ids(room_id, anchor_id)
        ReadCache.fetch("mf:#{room_id}:#{anchor_id}") do
          row = ANCHOR.first(Store.db, anchor_id, room_id)
          row.nil? ? nil : AFTER_IDS.select_map(Store.db, room_id, row["created_at"].to_s, anchor_id).map(&:to_i)
        end
      end

      def around(room_id, id)
        message = id > 0 ? find(id) : nil
        return last_page(room_id) if message.nil? || message.room.id != room_id

        MessageRows.present(rows_before(message) + BY_ID.all(Store.db, id) + rows_after(message))
      end

      def create(room_id, creator_id, client_message_id, html, text, direct = nil)
        once(room_id, creator_id, client_message_id) do |now|
          id = insert(room_id, creator_id, client_message_id, html, text, now)
          enqueue(id, room_id, creator_id, html, direct)
          Posted.new(id, true, now, nil)
        end
      end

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

      def delete(id, room_id)
        blob_ids = Store.write do
          ids = Files.blob_ids_for_messages([id])
          Store[:messages].where(id: id).delete
          Store[:rooms].where(id: room_id).update(updated_at: Store.now)
          ids
        end
        Files.purge_blobs(blob_ids)
      end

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
