require "road/cable"
require_relative "audience"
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
    class Subscription < Road::Cable::Subscription
      attr_reader :room_id, :present

      def initialize(channel, room_id)
        super(channel)
        @room_id = room_id
        @present = false
        @listener = nil
      end

      # Its place among those listening to a channel whose deliveries depend on a room.
      def hear(channel, token) = @listener = AUDIENCE.join(channel, token)
      def unhear = @listener&.leave

      def enter
        return 0 if @present

        @present = true
        1
      end

      def exit
        return false unless @present

        @present = false
        true
      end
    end

    # Campfire's Action Cable channels on top of Road::Cable::Connection.
    class Connection < Road::Cable::Connection
      ROOM_CHANNELS = %w[RoomChannel PresenceChannel TypingNotificationsChannel].freeze
      # HeartbeatChannel says only that the socket works. The page keeps its composer
      # locked without it.
      OTHER_CHANNELS = %w[HeartbeatChannel ReadRoomsChannel UnreadRoomsChannel].freeze

      def initialize(user_id, token, base_url)
        super()
        @user_id = user_id
        @token = token
        @base_url = base_url
      end

      private

      def connected
        socket.subscribe(Live::ACCESS) { |message| access_changed(message) }
      end

      def alive? = Store::Users.session?(@token)

      # message: "user:ID", "reset:ID" or "room:ID", from Live.
      def access_changed(message)
        kind, id = message.split(":")
        number = id.to_i
        case kind
        when "user" then disconnect(reason: "unauthorized", reconnect: false) if number == @user_id && !alive?
        when "reset" then disconnect(reason: "remote", reconnect: true) if number == @user_id
        when "room" then room_access_changed(number)
        end
      end

      # Someone left or was taken out of a room: its subscriptions go unless this person is still in it.
      def room_access_changed(room_id)
        lost = subscriptions.select { |_identifier, subscription| subscription.room_id == room_id }.keys
        return if lost.empty? || Store::Rooms.member?(@user_id, room_id)

        lost.each { |identifier| reject(identifier) }
      end

      # The subscription an identifier asks for, already listening, or nil when refused.
      def subscribed(identifier, params)
        channel = params["channel"].to_s
        stream = Tokens.verify(params["signed_stream_name"].to_s, "stream")
        room_id = requested_room(channel, params["room_id"].to_s, stream) or return nil

        in_room = ROOM_CHANNELS.include?(channel) || channel == "RoomMessagesChannel"
        return nil if in_room && !Store::Rooms.member?(@user_id, room_id)

        subscription = Subscription.new(channel, room_id)
        listen(identifier, subscription, stream)
        arrive(subscription) if channel == "PresenceChannel"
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

      def listen(identifier, subscription, stream)
        room_id = subscription.room_id
        subscription.handle = case subscription.channel
                              when "RoomMessagesChannel" then listen_messages(identifier, subscription.hear(Live.messages(room_id), @token), room_id)
                              when "TypingNotificationsChannel" then listen_typing(identifier, room_id)
                              when "ReadRoomsChannel" then listen_reads(identifier)
                              when "UnreadRoomsChannel" then listen_unreads(identifier, subscription.hear(Live::UNREADS, @token))
                              when "Turbo::StreamsChannel" then listen_sidebar(identifier, stream)
                              end
      end

      def listen_messages(identifier, listener, room_id)
        feed = RoomFeed.new(@base_url)
        socket.subscribe(listener.channel) do |message|
          json = listener.involvement(message, room_id).empty? ? "" : feed.json_for(message)
          deliver_json(identifier, json) unless json.empty?
        end
      end

      def listen_typing(identifier, room_id)
        socket.subscribe(Live.typing(room_id)) { |message| deliver_json(identifier, message) if Store::Rooms.reaches?(@token, room_id) }
      end

      def listen_reads(identifier)
        socket.subscribe(Live.reads(@user_id)) { |message| deliver_json(identifier, message) if alive? }
      end

      def listen_unreads(identifier, listener)
        socket.subscribe(listener.channel) do |message|
          room, at = message.split(":")
          next if ["", "invisible"].include?(listener.involvement(message, room.to_i))

          deliver_json(identifier, %({"roomId":#{room.to_i},"at":#{at.to_i}}))
        end
      end

      def listen_sidebar(identifier, stream)
        socket.subscribe(stream) { |message| deliver(identifier, sidebar_stream(message.to_i)) if alive? }
      end

      def unsubscribed(subscription)
        subscription.unhear
        leave(subscription)
      end

      # Something the page did: a tab shown or hidden, or someone typing.
      def perform(subscription, action, _data)
        case subscription.channel
        when "PresenceChannel" then presence(subscription, action)
        when "TypingNotificationsChannel" then typing(subscription.room_id, action)
        end
      end

      def presence(subscription, action)
        case action
        when "present" then arrive(subscription)
        when "absent" then leave(subscription)
        when "refresh" then Store::Presence.stay(@user_id, subscription.room_id) if subscription.present
        end
      end

      def typing(room_id, action)
        return unless action == "start" || action == "stop"

        person = Store::Users.find(@user_id)
        Live.typed(room_id, action, person) if !person.nil? && Store::Rooms.reaches?(@token, room_id)
      end

      def arrive(subscription)
        Store::Presence.arrive(@user_id, subscription.room_id, subscription.enter)
        Live.room_read(@user_id, subscription.room_id)
      end

      def leave(subscription)
        Store::Presence.leave(@user_id, subscription.room_id) if subscription.exit
      end

      # Puts the room in this person's sidebar as it is now, or takes it out. The page
      # sorts each list, and prepending an entry that is there replaces it.
      def sidebar_stream(room_id)
        room = Store::Rooms.find_for(@user_id, room_id)
        person = Store::Users.find(@user_id)
        return Views.turbo_stream(action: "remove", target: "list_room_#{room_id}") if room.nil? || person.nil? || room.involvement == "invisible"
        if room.direct?
          return Views.turbo_stream(action: "prepend", target: "direct_rooms",
            content: Views.users_sidebars_rooms_direct(room: room, user: person))
        end

        Views.turbo_stream(action: "prepend", target: "shared_rooms", content: Views.users_sidebars_rooms_shared(room: room))
      end
    end
  end
end
