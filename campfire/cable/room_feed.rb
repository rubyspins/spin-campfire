# frozen_string_literal: true

require "json"
require_relative "../store/messages"
require_relative "../ui/helpers"
require_relative "../views"

module Campfire
  module Cable
    # Turns a broadcast message id into this subscription's Turbo frame. Road.broadcast
    # carries at most 2,000 bytes and the same text for everyone, so each worker renders.
    class RoomFeed
      def initialize(socket, identifier, base_url)
        @socket = socket
        @identifier = identifier
        @base_url = base_url
      end

      def closed? = @socket.closed?

      # Called by Road's broadcast registry.
      def deliver_broadcast(message, _event = nil, _id = nil)
        record = Store::Messages.find(message.to_i)
        return false if record.nil?
        html = Views.messages_message(message: record, base_url: @base_url)
        stream = Views.turbo_stream("append", "messages_room_#{record.room.id}", html)
        @socket.send_text(JSON.generate({"identifier" => @identifier, "message" => stream}))
      end
    end
  end
end
