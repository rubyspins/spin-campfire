require_relative "../store/rooms"

module Campfire
  module Cable
    # The sessions listening to each channel on this worker, so that one query says which of
    # them a delivery may reach.
    class Audience
      # One subscription's place in the audience of a channel.
      class Listener
        attr_reader :channel, :token

        def initialize(audience, channel, token)
          @audience = audience
          @channel = channel
          @token = token
        end

        # The session's involvement in the room as this delivery starts, "" when it can't reach it.
        def involvement(message, room_id) = @audience.involvements(@channel, message, room_id)[@token] || ""
        def leave = @audience.leave(self)
      end

      # What the thread's current delivery found: session token => involvement in the room.
      Checked = Struct.new(:message, :involvements)

      def initialize
        @lock = Mutex.new
        @channels = {}
      end

      # Called before the socket listens, so every listener of a delivery is in its query.
      def join(channel, token)
        listener = Listener.new(self, channel, token)
        @lock.synchronize { (@channels[channel] ||= []) << listener }
        listener
      end

      def leave(listener)
        @lock.synchronize do
          listeners = @channels[listener.channel]
          next if listeners.nil?

          listeners.delete_if { |other| other.equal?(listener) }
          @channels.delete(listener.channel) if listeners.empty?
        end
      end

      # Road hands one delivery's String to every listener in turn: the first asks the database
      # for all of them. An equal String from another delivery asks again.
      def involvements(channel, message, room_id)
        last = Thread.current[:campfire_audience]
        return last.involvements if last && last.message.equal?(message)

        found = Store::Rooms.involvements(tokens(channel), room_id)
        Thread.current[:campfire_audience] = Checked.new(message, found)
        found
      end

      private

      def tokens(channel) = @lock.synchronize { (@channels[channel] || []).map(&:token) }.uniq
    end

    AUDIENCE = Audience.new
  end
end
