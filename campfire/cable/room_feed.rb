# frozen_string_literal: true

require_relative "../store/messages"
require_relative "../ui/helpers"
require_relative "../views"

module Campfire
  module Cable
    # Turns what Live says about a message into the Turbo stream that shows it.
    class RoomFeed
      def initialize(base_url)
        @base_url = base_url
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
