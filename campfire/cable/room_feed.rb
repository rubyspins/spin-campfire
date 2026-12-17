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
        stream = stream_for(message)
        return false if stream.empty?
        @socket.send_text(JSON.generate({"identifier" => @identifier, "message" => stream}))
      end

      # message: "create:ID", "update:ID", "delete:ID", "boost:ID:BOOST" or "unboost:ID:BOOST".
      def stream_for(message)
        kind, id, boost_id = message.split(":")
        return Views.turbo_stream("remove", "message_#{id}", "") if kind == "delete"
        return Views.turbo_stream("remove", "boost_#{boost_id}", "") if kind == "unboost"
        record = Store::Messages.find(id.to_i)
        return "" if record.nil?
        case kind
        when "create" then Views.turbo_stream("append", "messages_room_#{record.room.id}", Views.messages_message(message: record, base_url: @base_url))
        when "update" then Views.turbo_stream("replace", "presentation_message_#{id}", Views.messages_presentation(message: record), "maintain_scroll")
        when "boost"
          boost = record.boosts.find { |item| item.id == boost_id.to_i }
          boost.nil? ? "" : Views.turbo_stream("append", "boosts_message_#{id}", Views.messages_boosts_boost(boost: boost), "maintain_scroll")
        else ""
        end
      end
    end
  end
end
