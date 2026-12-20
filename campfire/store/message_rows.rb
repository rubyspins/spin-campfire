require_relative "database"
require_relative "files"
require_relative "rooms"
require_relative "../media"
require_relative "../ui/models"

module Campfire
  module Store
    # Rows of Messages::FULL as messages.
    module MessageRows
      extend self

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
        people = people_of(ids)
        rooms = Rooms.load_all(ROOMS.all(Store.db, ids)).to_h { |room| [room.id, room] }
        messages = rows.map { |row| message(row, people, rooms) }
        by_id = messages.to_h { |message| [message.id, message] }
        BOOSTS.each(Store.db, ids) { |row| add_boost(by_id, row, people) }
        add_attachments(by_id, ids)
        messages
      end

      private

      # The authors and boosters, by id.
      def people_of(ids) = PEOPLE.all(Store.db, ids, ids).to_h { |row| [row["id"].to_i, UI::Person.from(row)] }

      def message(row, people, rooms)
        UI::Message.new(id: row["id"].to_i, client_message_id: row["client_message_id"].to_s,
          body: row["body"].to_s, plain_text: row["plain_text"].to_s,
          created_at: row["created_at"].to_s, updated_at: row["updated_at"].to_s,
          creator: people[row["creator_id"].to_i] || UI::Person.new, room: rooms.fetch(row["room_id"].to_i))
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
    end
  end
end
