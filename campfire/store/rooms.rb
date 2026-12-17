# frozen_string_literal: true

require_relative "database"
require_relative "../ui/models"

module Campfire
  module Store
    module Rooms
      MEMBERSHIPS = "SELECT r.*, m.unread_at, m.involvement FROM rooms r JOIN memberships m ON m.room_id = r.id WHERE m.user_id = ? "

      # Every read of a room goes through the membership. nil when the user isn't in it.
      def self.find_for(user_id, room_id)
        row = Store.row(MEMBERSHIPS + "AND r.id = ?", [user_id, room_id])
        row.nil? ? nil : load(row)
      end

      def self.member?(user_id, room_id)
        !Store.row("SELECT 1 AS found FROM memberships WHERE user_id = ? AND room_id = ?", [user_id, room_id]).nil?
      end

      # The room's id for links, or 0 when the user is in no room.
      def self.first_id_for(user_id)
        row = Store.row("SELECT room_id FROM memberships WHERE user_id = ? ORDER BY id LIMIT 1", [user_id])
        row.nil? ? 0 : row["room_id"].to_i
      end

      # The first room ever made, which shows the welcome message. 0 when there is none.
      def self.original_id = Store.row("SELECT COALESCE(MIN(id), 0) AS id FROM rooms", [])["id"].to_i

      # The rooms in a user's sidebar, by name.
      def self.sidebar(user_id)
        Store.rows(MEMBERSHIPS + "AND m.involvement != 'invisible' ORDER BY LOWER(r.name), r.id", [user_id]).map { |row| load(row) }
      end

      # People the user has no direct room with yet, to suggest.
      def self.suggestions(user_id, limit)
        Store.rows("SELECT * FROM users WHERE status = 0 AND id != ? AND id NOT IN (" \
                   "SELECT others.user_id FROM memberships mine JOIN rooms r ON r.id = mine.room_id AND r.type = 'Rooms::Direct' " \
                   "JOIN memberships others ON others.room_id = r.id WHERE mine.user_id = ?) ORDER BY created_at, id LIMIT ?",
          [user_id, user_id, limit]).map { |row| UI::Person.from(row) }
      end

      def self.users(room_id)
        Store.rows("SELECT u.* FROM users u JOIN memberships m ON m.user_id = u.id WHERE m.room_id = ? ORDER BY u.id", [room_id]).map { |row| UI::Person.from(row) }
      end

      def self.load(row)
        room = UI::Room.from(row)
        room.unread = !row["unread_at"].nil?
        room.involvement = row["involvement"].to_s
        room.users = users(room.id) if room.direct?
        room
      end
    end
  end
end
