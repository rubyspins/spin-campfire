# frozen_string_literal: true

require "json"
require "road/server"
require_relative "../store/database"
require_relative "../ui/models"

module Campfire
  module Cable
    # What routes tell open pages, on every worker. Road.broadcast carries at most 2,000
    # bytes and the same text for everyone, so these send ids. Each socket reads the rest
    # and checks again that its person may see it.
    module Live
      ACCESS = "access"
      ROOMS = "rooms"
      UNREADS = "unreads"

      def self.messages(room_id) = "room:#{room_id}:messages"
      def self.typing(room_id) = "room:#{room_id}:typing"
      def self.reads(user_id) = "user:#{user_id}:reads"
      def self.user_rooms(user_id) = "user:#{user_id}:rooms"

      # kind: see RoomFeed#stream_for.
      def self.message_changed(room_id, kind, message_id, boost_id = 0)
        Road.broadcast(messages(room_id), boost_id > 0 ? "#{kind}:#{message_id}:#{boost_id}" : "#{kind}:#{message_id}")
        return unless kind == "create"
        row = Store.row("SELECT created_at FROM messages WHERE id = ?", [message_id])
        Road.broadcast(UNREADS, "#{room_id}:#{UI::Clock.milliseconds(row["created_at"].to_s)}") unless row.nil?
      end

      # A room was made, renamed or deleted, or other people are in it now.
      def self.room_changed(room_id)
        Road.broadcast(ACCESS, "room:#{room_id}")
        Road.broadcast(ROOMS, room_id.to_s)
      end

      # One person hid a room from their sidebar or brought it back.
      def self.sidebar_changed(user_id, room_id) = Road.broadcast(user_rooms(user_id), room_id.to_s)

      # Some of this person's sessions ended: signed out, deactivated or banned.
      def self.sessions_ended(user_id) = Road.broadcast(ACCESS, "user:#{user_id}")

      def self.room_read(user_id, room_id)
        at = UI::Clock.milliseconds(Store.now)
        Road.broadcast(reads(user_id), JSON.generate({"room_id" => room_id, "at" => at}))
      end

      def self.typed(room_id, action, person)
        Road.broadcast(typing(room_id), JSON.generate({"action" => action, "user" => {"id" => person.id, "name" => person.name}}))
      end
    end
  end
end
