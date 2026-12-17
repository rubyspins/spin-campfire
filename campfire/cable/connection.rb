# frozen_string_literal: true

require "json"
require_relative "room_feed"
require_relative "../store/rooms"
require_relative "../tokens"

module Campfire
  module Cable
    # One browser socket speaking Action Cable's JSON protocol.
    class Connection
      PROTOCOL = "actioncable-v1-json"
      PING_SECONDS = 3

      def initialize(user_id, base_url)
        @user_id = user_id
        @base_url = base_url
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

      # The room a signed "room:ID:messages" stream name is for, or 0.
      def room_for(token)
        match = Tokens.verify(token, "stream").match(/\Aroom:(\d+):messages\z/)
        match.nil? ? 0 : match[1].to_i
      end

      def subscribe(socket, identifier)
        params = JSON.parse(identifier)
        channel = params["channel"].to_s
        # Says only that the socket works. The page keeps its composer locked without it.
        return answer(socket, identifier, "confirm_subscription") if channel == "HeartbeatChannel"
        room_id = room_for(params["signed_stream_name"].to_s)
        allowed = channel == "RoomMessagesChannel" && Store::Rooms.member?(@user_id, room_id)
        if allowed
          entry = Entry.new("room:#{room_id}:messages", RoomFeed.new(socket, identifier, @base_url))
          @feeds[identifier] = entry
          Road::BROADCAST.subscribe(entry.channel, entry.feed)
        end
        answer(socket, identifier, allowed ? "confirm_subscription" : "reject_subscription")
      end

      def answer(socket, identifier, type)
        socket.send_text(JSON.generate({"identifier" => identifier, "type" => type}))
      end
    end
  end
end
