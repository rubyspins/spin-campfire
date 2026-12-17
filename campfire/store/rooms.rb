# frozen_string_literal: true

require_relative "database"

module Campfire
  module Store
    module Rooms
      # Every read of a room goes through the membership.
      def self.find_for(user_id, room_id)
        Store.row("SELECT r.id, r.name, r.type FROM rooms r JOIN memberships m ON m.room_id = r.id WHERE r.id = ? AND m.user_id = ?", [room_id, user_id])
      end

      def self.member?(user_id, room_id) = !find_for(user_id, room_id).nil?
    end
  end
end
