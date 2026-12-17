# frozen_string_literal: true

require "json"
require_relative "room_feed"
require_relative "../store/rooms"

module Campfire
  module Cable
    # One browser socket speaking Action Cable's JSON protocol.
    class Connection
      PROTOCOL = "actioncable-v1-json"
      PING_SECONDS = 3

      def initialize(user_id)
        @user_id = user_id
        @feeds = {}
      end

      def opened(socket)
        socket.send_text(JSON.generate({"type" => "welcome"}))
        socket.every(PING_SECONDS)
      end

      def tick(socket)
        socket.send_text(JSON.generate({"type" => "ping", "message" => Time.now.to_i}))
      end

      def received(socket, data)
        packet = JSON.parse(data)
        identifier = packet["identifier"].to_s
        subscribe(socket, identifier) if packet["command"].to_s == "subscribe" && !@feeds.key?(identifier)
      rescue JSON::ParserError
        socket.close(1003)
      end

      def closed(_socket)
        @feeds.each_value { |entry| Road::BROADCAST.unsubscribe(entry.channel, entry.feed) }
      end

      Entry = Struct.new(:channel, :feed)

      private

      def subscribe(socket, identifier)
        params = JSON.parse(identifier)
        room_id = params["room_id"].to_i
        allowed = params["channel"].to_s == "RoomMessagesChannel" && Store::Rooms.member?(@user_id, room_id)
        if allowed
          entry = Entry.new("room:#{room_id}:messages", RoomFeed.new(socket, identifier))
          @feeds[identifier] = entry
          Road::BROADCAST.subscribe(entry.channel, entry.feed)
        end
        type = allowed ? "confirm_subscription" : "reject_subscription"
        socket.send_text(JSON.generate({"identifier" => identifier, "type" => type}))
      end
    end
  end
end
