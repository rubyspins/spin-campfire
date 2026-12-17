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
      message = Store::Messages.find(message_id)
      turbo_streams Views.turbo_stream("append", "messages_room_#{id}", Views.messages_message(message: message, base_url: base_url))
    end

    # The page asks on every (re)connection. since: milliseconds since the epoch.
    get "/rooms/:id(int)/refresh" do |id|
      not_found! unless Store::Rooms.member?(current_user_id, id)
      since = UI::Clock.database(query["since"].to_s.to_i)
      url = base_url
      created = Store::Messages.created_since(id, since)
      streams = +""
      streams << Views.turbo_stream("append", "messages_room_#{id}", Views.messages_list(created, url)) unless created.empty?
      Store::Messages.updated_since(id, since).each do |message|
        streams << Views.turbo_stream("replace", "message_#{message.id}", Views.messages_message(message: message, base_url: url))
      end
      turbo_streams streams
    end

    get "/searches" do
      q = query["q"].to_s
      messages = Store::Messages.search(current_user_id, q)
      page = new_page("Search")
      page.body_class = "sidebar searches"
      page.nav = Views.searches_index_nav(query: q, count: messages.length, searches: [])
      page.footer = Views.searches_index_footer(query: q, back: "/")
      show page, Views.searches_index(messages: messages, base_url: page.base_url)
    end
  end
end
