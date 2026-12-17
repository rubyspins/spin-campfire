# frozen_string_literal: true

require_relative "database"

module Campfire
  module Store
    # Who has a room open: memberships.connections counts their visible tabs. Pages repeat
    # themselves every 50 seconds, so a count older than a minute belongs to tabs that are
    # gone. A trigger marks new messages unread for everyone who isn't here.
    module Presence
      SECONDS = 60
      PLACE = "WHERE user_id = ? AND room_id = ?"

      # added is 1 for a tab not counted yet, else 0. Reads the room.
      def self.arrive(user_id, room_id, added)
        now = Store.now
        Store.rows("UPDATE memberships SET connections = CASE WHEN connected_at >= ? THEN MAX(connections + ?, 1) ELSE 1 END, " \
                   "connected_at = ?, unread_at = NULL, updated_at = ? #{PLACE}", [cutoff, added, now, now, user_id, room_id])
      end

      def self.stay(user_id, room_id)
        now = Store.now
        Store.rows("UPDATE memberships SET connections = CASE WHEN connected_at >= ? THEN MAX(connections, 1) ELSE 1 END, " \
                   "connected_at = ?, updated_at = ? #{PLACE}", [cutoff, now, now, user_id, room_id])
      end

      def self.leave(user_id, room_id)
        since = cutoff
        Store.rows("UPDATE memberships SET connections = CASE WHEN connected_at >= ? THEN MAX(connections - 1, 0) ELSE 0 END, " \
                   "connected_at = CASE WHEN connected_at >= ? AND connections > 1 THEN connected_at END, updated_at = ? #{PLACE}",
          [since, since, Store.now, user_id, room_id])
      end

      # At start nobody is connected yet, whatever a stopped server left behind.
      def self.reset
        Store.rows("UPDATE memberships SET connections = 0, connected_at = NULL WHERE connections != 0 OR connected_at IS NOT NULL", [])
      end

      def self.cutoff = (Time.now.utc - SECONDS).strftime("%Y-%m-%d %H:%M:%S.%6N")
    end
  end
end
