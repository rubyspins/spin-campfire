require_relative "database"

module Campfire
  module Store
    # Who has a room open: memberships.connections counts their visible tabs.
    module Presence
      extend self

      SECONDS = 60

      def arrive(user_id, room_id, added)
        now = Store.now
        seat(user_id, room_id).update(connections: counted(Spinoff[:connections] + added, 1), connected_at: now, unread_at: nil, updated_at: now)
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

      def reset = Store[:memberships].exclude(connections: 0, connected_at: nil).update(connections: 0, connected_at: nil)
      def seat(user_id, room_id) = Store[:memberships].where(user_id: user_id, room_id: room_id)
      def counted(count, least) = Spinoff.case({(Spinoff[:connected_at] >= cutoff) => Spinoff.function(:greatest, count, least)}, least)
      def cutoff = (Time.now.utc - SECONDS).strftime("%Y-%m-%d %H:%M:%S.%6N")
    end
  end
end
