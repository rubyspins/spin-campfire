# frozen_string_literal: true

require "json"
require_relative "live"
require_relative "room_feed"
require_relative "../store/presence"
require_relative "../store/rooms"
require_relative "../store/users"
require_relative "../tokens"
require_relative "../views"

module Campfire
  module Cable
    # What one page asked to hear about. room_id is 0 for channels that aren't a room's.
    class Subscription
      attr_reader :channel, :room_id
      attr_accessor :present, :handle

      def initialize(channel, room_id)
        @channel = channel
        @room_id = room_id
        @present = false
        @handle = nil
      end
    end

    # One browser socket speaking Action Cable's JSON protocol.
    class Connection
      PROTOCOL = "actioncable-v1-json"
      PING_SECONDS = 3
      MAX_COMMAND = 16 * 1024
      MAX_SUBSCRIPTIONS = 32
      ROOM_CHANNELS = %w[RoomChannel PresenceChannel TypingNotificationsChannel].freeze
      # HeartbeatChannel says only that the socket works. The page keeps its composer
      # locked without it.
      OTHER_CHANNELS = %w[HeartbeatChannel ReadRoomsChannel UnreadRoomsChannel].freeze

      def initialize(user_id, token, base_url)
        @user_id = user_id
        @token = token
        @base_url = base_url
        @subscriptions = {}
      end

      def opened(socket)
        socket.send_text(JSON.generate({"type" => "welcome"}))
        socket.every(PING_SECONDS)
        socket.subscribe(Live::ACCESS) { |message| access_changed(socket, message) }
      end

      # Also ends a socket that missed the news of its session's end.
      def tick(socket)
        return unless signed_in?(socket)
        socket.send_text(JSON.generate({"type" => "ping", "message" => Time.now.to_i}))
      end

      def received(socket, data)
        return socket.close(1009) if data.bytesize > MAX_COMMAND
        packet = JSON.parse(data)
        return socket.close(1003) unless packet.is_a?(Hash)
        identifier = packet["identifier"].to_s
        case packet["command"].to_s
        when "subscribe" then subscribe(socket, identifier)
        when "unsubscribe" then unsubscribe(socket, identifier)
        when "message" then perform(identifier, packet["data"].to_s)
        end
      rescue JSON::ParserError
        socket.close(1003)
      end

      def closed(_socket)
        @subscriptions.each_value { |subscription| leave(subscription) }
        @subscriptions.clear
      end

      private

      # As Rails' remote disconnect with reconnect: the client connects again with its cookie.
      def reconnect(socket)
        socket.send_text(JSON.generate({"type" => "disconnect", "reason" => "remote", "reconnect" => true}))
        socket.close(1000)
      end

      def signed_in?(socket)
        return true if Store::Users.session?(@token)
        socket.send_text(JSON.generate({"type" => "disconnect", "reason" => "unauthorized", "reconnect" => false}))
        socket.close(1000)
        false
      end

      # message: "user:ID", "reset:ID" or "room:ID", from Live.
      def access_changed(socket, message)
        kind, id = message.split(":")
        return signed_in?(socket) if kind == "user" && id.to_i == @user_id
        return reconnect(socket) if kind == "reset" && id.to_i == @user_id
        return unless kind == "room"
        lost = @subscriptions.select { |_identifier, subscription| subscription.room_id == id.to_i }.keys
        return if lost.empty? || Store::Rooms.member?(@user_id, id.to_i)
        lost.each do |identifier|
          unsubscribe(socket, identifier)
          answer(socket, identifier, "reject_subscription")
        end
      end

      def subscribe(socket, identifier)
        return answer(socket, identifier, "confirm_subscription") if @subscriptions.key?(identifier)
        subscription = @subscriptions.length < MAX_SUBSCRIPTIONS ? requested(socket, identifier) : nil
        return answer(socket, identifier, "reject_subscription") if subscription.nil?
        @subscriptions[identifier] = subscription
        arrive(subscription) if subscription.channel == "PresenceChannel"
        answer(socket, identifier, "confirm_subscription")
      end

      # The subscription an identifier asks for, already listening, or nil when refused.
      def requested(socket, identifier)
        params = JSON.parse(identifier)
        return nil unless params.is_a?(Hash)
        channel = params["channel"].to_s
        stream = Tokens.verify(params["signed_stream_name"].to_s, "stream")
        room_id = 0
        if ROOM_CHANNELS.include?(channel)
          asked = params["room_id"].to_s
          room_id = asked.to_i if asked.match?(/\A\d{1,18}\z/)
        elsif channel == "RoomMessagesChannel"
          match = stream.match(/\Aroom:(\d+):messages\z/)
          room_id = match[1].to_i unless match.nil?
        elsif channel == "Turbo::StreamsChannel"
          return nil unless [Live::ROOMS, Live.user_rooms(@user_id)].include?(stream)
        elsif !OTHER_CHANNELS.include?(channel)
          return nil
        end
        in_room = ROOM_CHANNELS.include?(channel) || channel == "RoomMessagesChannel"
        return nil if in_room && !Store::Rooms.member?(@user_id, room_id)
        subscription = Subscription.new(channel, room_id)
        listen(socket, identifier, subscription, stream)
        subscription
      end

      def listen(socket, identifier, subscription, stream)
        room_id = subscription.room_id
        case subscription.channel
        when "RoomMessagesChannel"
          feed = RoomFeed.new(@base_url)
          subscription.handle = socket.subscribe(Live.messages(room_id)) do |message|
            html = Store::Rooms.reaches?(@token, room_id) ? feed.stream_for(message) : ""
            deliver(socket, identifier, html) unless html.empty?
          end
        when "TypingNotificationsChannel"
          subscription.handle = socket.subscribe(Live.typing(room_id)) do |message|
            deliver_json(socket, identifier, message) if Store::Rooms.reaches?(@token, room_id)
          end
        when "ReadRoomsChannel"
          subscription.handle = socket.subscribe(Live.reads(@user_id)) do |message|
            deliver_json(socket, identifier, message) if Store::Users.session?(@token)
          end
        when "UnreadRoomsChannel"
          subscription.handle = socket.subscribe(Live::UNREADS) do |message|
            room, at = message.split(":")
            deliver_json(socket, identifier, %({"roomId":#{room.to_i},"at":#{at.to_i}})) if Store::Rooms.listed?(@token, room.to_i)
          end
        when "Turbo::StreamsChannel"
          subscription.handle = socket.subscribe(stream) do |message|
            deliver(socket, identifier, sidebar_stream(message.to_i)) if Store::Users.session?(@token)
          end
        end
      end

      def unsubscribe(socket, identifier)
        subscription = @subscriptions.delete(identifier)
        return if subscription.nil?
        socket.unsubscribe(subscription.handle) unless subscription.handle.nil?
        leave(subscription)
      end

      # Something the page did: a tab shown or hidden, or someone typing.
      def perform(identifier, data)
        subscription = @subscriptions[identifier]
        return if subscription.nil?
        params = JSON.parse(data)
        action = params.is_a?(Hash) ? params["action"].to_s : ""
        if subscription.channel == "PresenceChannel"
          case action
          when "present" then arrive(subscription)
          when "absent" then leave(subscription)
          when "refresh" then Store::Presence.stay(@user_id, subscription.room_id) if subscription.present
          end
        elsif subscription.channel == "TypingNotificationsChannel" && %w[start stop].include?(action)
          person = Store::Users.find(@user_id)
          Live.typed(subscription.room_id, action, person) if !person.nil? && Store::Rooms.reaches?(@token, subscription.room_id)
        end
      end

      def arrive(subscription)
        Store::Presence.arrive(@user_id, subscription.room_id, subscription.present ? 0 : 1)
        subscription.present = true
        Live.room_read(@user_id, subscription.room_id)
      end

      def leave(subscription)
        return unless subscription.present
        subscription.present = false
        Store::Presence.leave(@user_id, subscription.room_id)
      end

      # Puts the room in this person's sidebar as it is now, or takes it out. The page
      # sorts each list, and prepending an entry that is there replaces it.
      def sidebar_stream(room_id)
        room = Store::Rooms.find_for(@user_id, room_id)
        person = Store::Users.find(@user_id)
        return Views.turbo_stream("remove", "list_room_#{room_id}", "") if room.nil? || person.nil? || room.involvement == "invisible"
        return Views.turbo_stream("prepend", "direct_rooms", Views.users_sidebars_rooms_direct(room: room, user: person)) if room.direct?
        Views.turbo_stream("prepend", "shared_rooms", Views.users_sidebars_rooms_shared(room: room))
      end

      def answer(socket, identifier, type)
        socket.send_text(JSON.generate({"identifier" => identifier, "type" => type}))
      end

      def deliver(socket, identifier, html) = deliver_json(socket, identifier, JSON.generate(html))

      def deliver_json(socket, identifier, json)
        socket.send_text(%({"identifier":#{JSON.generate(identifier)},"message":#{json}}))
      end
    end
  end
end
