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
        number = id.to_i
        case kind
        when "user" then signed_in?(socket) if number == @user_id
        when "reset" then reconnect(socket) if number == @user_id
        when "room" then room_access_changed(socket, number)
        end
      end

      # Someone left or was taken out of a room: its subscriptions go unless this person is still in it.
      def room_access_changed(socket, room_id)
        lost = @subscriptions.select { |_identifier, subscription| subscription.room_id == room_id }.keys
        return if lost.empty? || Store::Rooms.member?(@user_id, room_id)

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
        room_id = requested_room(channel, params["room_id"].to_s, stream)
        return nil if room_id.nil?

        in_room = ROOM_CHANNELS.include?(channel) || channel == "RoomMessagesChannel"
        return nil if in_room && !Store::Rooms.member?(@user_id, room_id)

        subscription = Subscription.new(channel, room_id)
        listen(socket, identifier, subscription, stream)
        subscription
      end

      # The room a channel is about (0 for none), or nil when the channel is refused.
      def requested_room(channel, asked, stream)
        if ROOM_CHANNELS.include?(channel)
          asked.match?(/\A\d{1,18}\z/) ? asked.to_i : 0
        elsif channel == "RoomMessagesChannel"
          match = stream.match(/\Aroom:(\d+):messages\z/)
          match.nil? ? 0 : match[1].to_i
        elsif channel == "Turbo::StreamsChannel"
          [Live::ROOMS, Live.user_rooms(@user_id)].include?(stream) ? 0 : nil
        else
          OTHER_CHANNELS.include?(channel) ? 0 : nil
        end
      end

      def listen(socket, identifier, subscription, stream)
        room_id = subscription.room_id
        case subscription.channel
        when "RoomMessagesChannel" then subscription.handle = listen_messages(socket, identifier, room_id)
        when "TypingNotificationsChannel" then subscription.handle = listen_typing(socket, identifier, room_id)
        when "ReadRoomsChannel" then subscription.handle = listen_reads(socket, identifier)
        when "UnreadRoomsChannel" then subscription.handle = listen_unreads(socket, identifier)
        when "Turbo::StreamsChannel" then subscription.handle = listen_sidebar(socket, identifier, stream)
        end
      end

      def listen_messages(socket, identifier, room_id)
        feed = RoomFeed.new(@base_url)
        socket.subscribe(Live.messages(room_id)) do |message|
          html = Store::Rooms.reaches?(@token, room_id) ? feed.stream_for(message) : ""
          deliver(socket, identifier, html) unless html.empty?
        end
      end

      def listen_typing(socket, identifier, room_id)
        socket.subscribe(Live.typing(room_id)) do |message|
          deliver_json(socket, identifier, message) if Store::Rooms.reaches?(@token, room_id)
        end
      end

      def listen_reads(socket, identifier)
        socket.subscribe(Live.reads(@user_id)) do |message|
          deliver_json(socket, identifier, message) if Store::Users.session?(@token)
        end
      end

      def listen_unreads(socket, identifier)
        socket.subscribe(Live::UNREADS) do |message|
          room, at = message.split(":")
          deliver_json(socket, identifier, %({"roomId":#{room.to_i},"at":#{at.to_i}})) if Store::Rooms.listed?(@token, room.to_i)
        end
      end

      def listen_sidebar(socket, identifier, stream)
        socket.subscribe(stream) do |message|
          deliver(socket, identifier, sidebar_stream(message.to_i)) if Store::Users.session?(@token)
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
        case subscription.channel
        when "PresenceChannel" then presence(subscription, action)
        when "TypingNotificationsChannel" then typing(subscription, action)
        end
      end

      # :reek:ControlParameter: the page names the step
      def presence(subscription, action)
        case action
        when "present" then arrive(subscription)
        when "absent" then leave(subscription)
        when "refresh" then Store::Presence.stay(@user_id, subscription.room_id) if subscription.present
        end
      end

      def typing(subscription, action)
        return unless action == "start" || action == "stop"

        room_id = subscription.room_id
        person = Store::Users.find(@user_id)
        Live.typed(room_id, action, person) if !person.nil? && Store::Rooms.reaches?(@token, room_id)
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
