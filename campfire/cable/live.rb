require "json"
require "road/server"
require_relative "../store/database"
require_relative "../ui/models"

module Campfire
  module Cable
    # What routes tell open pages, on every worker.
    module Live
      extend self

      ACCESS = "access"
      ROOMS = "rooms"
      UNREADS = "unreads"

      def messages(room_id) = "room:#{room_id}:messages"
      def typing(room_id) = "room:#{room_id}:typing"
      def reads(user_id) = "user:#{user_id}:reads"
      def user_rooms(user_id) = "user:#{user_id}:rooms"
      def sidebar_changed(user_id, room_id) = Road.broadcast(user_rooms(user_id), room_id.to_s)
      def sessions_ended(user_id) = Road.broadcast(ACCESS, "user:#{user_id}")
      def password_changed(user_id) = Road.broadcast(ACCESS, "reset:#{user_id}")

      def room_read(user_id, room_id)
        Road.broadcast(reads(user_id), JSON.generate({ "room_id" => room_id, "at" => UI::Clock.milliseconds(Store.now) }))
      end

      def typed(room_id, action, person)
        Road.broadcast(typing(room_id), JSON.generate({ "action" => action, "user" => { "id" => person.id, "name" => person.name } }))
      end

      def message_created(room_id, message_id, created_at)
        message_changed(room_id, "create", message_id)
        Road.broadcast(UNREADS, "#{room_id}:#{UI::Clock.milliseconds(created_at)}")
      end

      def message_changed(room_id, kind, message_id, boost_id = 0)
        Road.broadcast(messages(room_id), boost_id > 0 ? "#{kind}:#{message_id}:#{boost_id}" : "#{kind}:#{message_id}")
      end

      def room_changed(room_id)
        Road.broadcast(ACCESS, "room:#{room_id}")
        Road.broadcast(ROOMS, room_id.to_s)
      end
    end
  end
end
