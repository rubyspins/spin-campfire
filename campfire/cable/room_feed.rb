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
        return Views.turbo_stream(action: "remove", target: "message_#{id}") if kind == "delete"
        return Views.turbo_stream(action: "remove", target: "boost_#{boost_id}") if kind == "unboost"

        record = Store::Messages.find(id.to_i)
        record.nil? ? "" : shown(kind, record, boost_id.to_i)
      end

      def shown(kind, message, boost_id)
        case kind
        when "create"
          Views.turbo_stream(action: "append", target: "messages_room_#{message.room.id}",
            content: Views.messages_message(message: message, base_url: @base_url))
        when "update"
          Views.turbo_stream(action: "replace", target: "presentation_message_#{message.id}", content: Views.messages_presentation(message: message),
            attributes: "maintain_scroll")
        when "boost"
          boost = message.boosts.find { |item| item.id == boost_id }
          if boost
            Views.turbo_stream(action: "append", target: "boosts_message_#{message.id}", content: Views.messages_boosts_boost(boost: boost),
              attributes: "maintain_scroll")
          else
            ""
          end
        else ""
        end
      end
    end
  end
end
