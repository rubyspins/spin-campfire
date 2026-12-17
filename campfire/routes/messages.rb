# frozen_string_literal: true

require "securerandom"
require_relative "../app"
require_relative "../content"
require_relative "../store/rooms"
require_relative "../store/messages"

module Campfire
  class App < Road
    # Above Content's limit after form encoding. Road's default is 64 KiB.
    MAX_MESSAGE_BODY = 320 * 1024

    post "/rooms/:id(int)/messages", max_body: MAX_MESSAGE_BODY do |id|
      user_id = current_user_id
      not_found! unless Store::Rooms.member?(user_id, id)
      body = form["message[body]"].to_s
      halt 422, {error: "too_large"} if body.bytesize > Content::MAX_BYTES
      halt 422, {error: "encoding"} unless body.dup.force_encoding(Encoding::UTF_8).valid_encoding?
      content = Content.new(body)
      halt 422, {error: "empty"} if content.empty?
      client_id = form["message[client_message_id]"].to_s
      client_id = SecureRandom.uuid if client_id.empty?
      message_id = Store::Messages.create(id, user_id, client_id, content.html, content.text)
      Road.broadcast("room:#{id}:messages", message_id.to_s)
      content_type "text/vnd.turbo-stream.html; charset=utf-8"
      row = Store::Messages.find(message_id)
      body_html = Views.messages_message(message: row)
      res.body = %(<turbo-stream action="append" target="messages_room_#{id}"><template>#{body_html}</template></turbo-stream>)
      nil
    end

    get "/searches" do
      q = query["q"].to_s
      page "Search", Views.searches_index(query: q, messages: Store::Messages.search(current_user_id, q))
    end
  end
end
