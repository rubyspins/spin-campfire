# frozen_string_literal: true

require "json"
require_relative "../store/messages"
require_relative "../views"

module Campfire
  module Cable
    # Turns a broadcast message id into this subscription's Turbo frame. Road.broadcast
    # carries at most 2,000 bytes and the same text for everyone, so each worker renders.
    class RoomFeed
      def initialize(socket, identifier)
        @socket = socket
        @identifier = identifier
      end

      def closed? = @socket.closed?

      # Called by Road's broadcast registry.
      def deliver_broadcast(message, _event = nil, _id = nil)
        row = Store::Messages.find(message.to_i)
        return false if row.nil?
        html = Views.messages_message(message: row)
        stream = %(<turbo-stream action="append" target="messages_room_#{row["room_id"]}"><template>#{html}</template></turbo-stream>)
        @socket.send_text(JSON.generate({"identifier" => @identifier, "message" => stream}))
      end
    end
  end
end
