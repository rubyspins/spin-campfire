require "json"
require_relative "../store/messages"
require_relative "../ui/helpers"
require_relative "../views"

module Campfire
  module Cable
    # Turns what Live says about a message into the Turbo stream that shows it.
    class RoomFeed
      # The last delivery a thread rendered, for the rest of its listeners.
      Rendered = Struct.new(:message, :base_url, :json)

      def initialize(base_url) = @base_url = base_url

      # The stream as JSON, or "" when there is nothing to show. Road hands one delivery's String
      # to every listener in turn, so the first renders it and the others reuse that. An equal
      # String from another delivery is rendered again: the message may have changed since.
      def json_for(message)
        last = Thread.current[:campfire_rendered]
        return last.json if last && last.message.equal?(message) && last.base_url == @base_url

        html = stream_for(message)
        json = html.empty? ? "" : JSON.generate(html)
        Thread.current[:campfire_rendered] = Rendered.new(message, @base_url, json)
        json
      end

      private

      def stream_for(message)
        kind, id, boost_id = message.split(":")
        return Views.turbo_stream("remove", "message_#{id}", "") if kind == "delete"
        return Views.turbo_stream("remove", "boost_#{boost_id}", "") if kind == "unboost"

        record = Store::Messages.find(id.to_i)
        record.nil? ? "" : shown(kind, record, boost_id.to_i)
      end

      def shown(kind, message, boost_id)
        case kind
        when "create"
          Views.turbo_stream("append", "messages_room_#{message.room.id}", Views.messages_message(message: message, base_url: @base_url))
        when "update"
          Views.turbo_stream("replace", "presentation_message_#{message.id}", Views.messages_presentation(message: message), "maintain_scroll")
        when "boost"
          boost = message.boosts.find { |item| item.id == boost_id }
          boost ? Views.turbo_stream("append", "boosts_message_#{message.id}", Views.messages_boosts_boost(boost: boost), "maintain_scroll") : ""
        else ""
        end
      end
    end
  end
end
