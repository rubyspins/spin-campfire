# frozen_string_literal: true

require_relative "database"

module Campfire
  module Store
    # Who has a room open: memberships.connections counts their visible tabs. Pages repeat
    # themselves every 50 seconds, so a count older than a minute belongs to tabs that are
    # gone. A trigger marks new messages unread for everyone who isn't here.
    module Presence
      extend self

      SECONDS = 60

      # added is 1 for a tab not counted yet, else 0. Reads the room.
      def arrive(user_id, room_id, added)
        now = Store.now
        seat(user_id, room_id).update(connections: counted(Spinoff[:connections] + added, 1),
          connected_at: now, unread_at: nil, updated_at: now)
      end

      def stay(user_id, room_id)
        now = Store.now
        seat(user_id, room_id).update(connections: counted(:connections, 1), connected_at: now, updated_at: now)
      end

      def leave(user_id, room_id)
        others = (Spinoff[:connected_at] >= cutoff) & (Spinoff[:connections] > 1)
        seat(user_id, room_id).update(connections: counted(Spinoff[:connections] - 1, 0),
          connected_at: Spinoff.case({others => :connected_at}, nil), updated_at: Store.now)
      end

      # At start nobody is connected yet, whatever a stopped server left behind.
      def reset
        Store[:memberships].exclude(connections: 0, connected_at: nil).update(connections: 0, connected_at: nil)
      end

      def seat(user_id, room_id) = Store[:memberships].where(user_id: user_id, room_id: room_id)

      # The count, at least least. An old one belongs to tabs that are gone, so it starts over.
      def counted(count, least)
        Spinoff.case({(Spinoff[:connected_at] >= cutoff) => Spinoff.function(:max, count, least)}, least)
      end

      def cutoff = (Time.now.utc - SECONDS).strftime("%Y-%m-%d %H:%M:%S.%6N")
    end
  end
end
