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
        record.nil? ? "" : shown(kind, record, boost_id.to_i)
      end

      private

      def shown(kind, message, boost_id)
        case kind
        when "create"
          Views.turbo_stream("append", "messages_room_#{message.room.id}", Views.messages_message(message: message, base_url: @base_url))
        when "update"
          Views.turbo_stream("replace", "presentation_message_#{message.id}", Views.messages_presentation(message: message), "maintain_scroll")
        when "boost" then boosted(message, boost_id)
        else ""
        end
      end

      def boosted(message, boost_id)
        boost = message.boosts.find { |item| item.id == boost_id }
        return "" if boost.nil?

        Views.turbo_stream("append", "boosts_message_#{message.id}", Views.messages_boosts_boost(boost: boost), "maintain_scroll")
      end
    end
  end
end
