require "securerandom"
require_relative "../app"
require_relative "../cable/live"
require_relative "../content"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/rooms"
require_relative "../store/messages"

module Campfire
  module MessageHelpers
    MAX_QUERY = 500

    def reachable_message(id)
      message = Store::Messages.find_for(current_user_id, id)
      not_found! if message.nil?
      message
    end

    def room_message(room_id, id)
      message = reachable_message(id)
      not_found! unless message.room.id == room_id
      message
    end

    # The author's, or an administrator's.
    def allow_change!(message)
      halt 403, "" unless Store::Users.find(current_user_id).can_administer?(message.creator.id)
    end

    def show_message(message)
      show_frame Views.messages_message(message: message, base_url: base_url)
    end

    def edit_message(message)
      allow_change!(message)
      show_frame Views.messages_edit(message: message)
    end

    def update_message(message)
      allow_change!(message)
      content = submitted_content
      Store::Messages.update(message.id, content.html, content.text)
      announce(message.room.id, "update", message.id)
      redirect message.path, 303
    end

    def delete_message(message)
      allow_change!(message)
      Store::Messages.delete(message.id, message.room.id)
      announce(message.room.id, "delete", message.id)
      turbo_streams Views.turbo_stream("remove", "message_#{message.id}", "")
    end

    # The cleaned message[body], with mentions by name in its plain text.
    def submitted_content
      body = form["message[body]"].to_s
      halt 422, {error: "too_large"} if body.bytesize > Content::MAX_BYTES
      halt 422, {error: "encoding"} unless body.dup.force_encoding(Encoding::UTF_8).valid_encoding?

      content = Content.new(body) { |sgid| Store::Users.mentioned_name(sgid) }
      halt 422, {error: "empty"} if content.empty?

      content
    end

    def search_text(value) = value.valid_encoding? ? value[0, MAX_QUERY].to_s : ""

    # Tells open pages what happened to a message.
    def announce(room_id, kind, message_id, boost_id = 0)
      Cable::Live.message_changed(room_id, kind, message_id, boost_id)
    end
  end

  class App < Road
    extend MessageHelpers

    # Above Content's limit after form encoding. Road's default is 64 KiB.
    MAX_MESSAGE_BODY = 320 * 1024
    MAX_BOOST = 16

    post "/rooms/:id(int)/messages", max_body: Store::Files::MAX_BODY_BYTES do |id|
      user_id = current_user_id
      room = Store::Rooms.find_for(user_id, id)
      if room.nil?
        status 404
        html Views.messages_room_not_found
        next
      end
      client_id = form["message[client_message_id]"].to_s
      client_id = SecureRandom.uuid if client_id.empty?
      halt 422, {error: "client_message_id"} if client_id.bytesize > 128 || !client_id.valid_encoding?

      file = upload("message[attachment]") || upload("attachment")
      if file
        staged = nil
        posted = nil
        begin
          staged = Store::Files.stage(file)
          meta = Media.analyze(staged.path, staged.content_type)
          posted = Store::Messages.create_attachment(id, user_id, client_id, staged, meta)
          staged = nil
        rescue Store::Files::TooLargeError
          halt 413, {error: "too_large"}
        ensure
          Store::Files.discard(staged) unless staged.nil?
        end
        if posted.created
          Media.prepare_thumbnail(posted.blob) unless posted.blob.nil?
          Cable::Live.message_created(id, posted.id, posted.created_at)
        end
        message = Store::Messages.find(posted.id)
        next turbo_streams Views.turbo_stream("append", "messages_room_#{id}", Views.messages_message(message: message, base_url: base_url))
      end
      content = submitted_content
      posted = Store::Messages.create(id, user_id, client_id, content.html, content.text, room.direct?)
      if posted.created
        Cable::Live.message_created(id, posted.id, posted.created_at)
        message = UI::Message.new(id: posted.id, client_message_id: client_id, body: content.html, plain_text: content.text,
          created_at: posted.created_at, updated_at: posted.created_at, creator: Store::Users.find(user_id), room: room)
      else
        message = Store::Messages.find(posted.id)
      end
      turbo_streams Views.turbo_stream("append", "messages_room_#{id}", Views.messages_message(message: message, base_url: base_url))
    end

    # The page of messages beside one, for scrolling. 204 when there are no more.
    get "/rooms/:id(int)/messages" do |id|
      not_found! unless Store::Rooms.member?(current_user_id, id)
      cached_page(etag: true, vary: PAGE_VARY) do
        before = query["before"].to_s
        after = query["after"].to_s
        messages = if !before.empty? then Store::Messages.before(room_message(id, before.to_i))
                   elsif !after.empty? then Store::Messages.after(room_message(id, after.to_i))
                   else Store::Messages.last_page(id)
                   end
        halt 204 if messages.empty?

        revalidated
        html(Views.messages_list(messages, base_url))
      end
    end

    get("/rooms/:room(int)/messages/:id(int)") { |room, id| show_message(room_message(room, id)) }
    get("/rooms/:room(int)/messages/:id(int)/edit") { |room, id| edit_message(room_message(room, id)) }
    patch("/rooms/:room(int)/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |room, id| update_message(room_message(room, id)) }
    put("/rooms/:room(int)/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |room, id| update_message(room_message(room, id)) }
    delete("/rooms/:room(int)/messages/:id(int)") { |room, id| delete_message(room_message(room, id)) }

    get("/messages/:id(int)") { |id| show_message(reachable_message(id)) }
    get("/messages/:id(int)/edit") { |id| edit_message(reachable_message(id)) }
    patch("/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |id| update_message(reachable_message(id)) }
    put("/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |id| update_message(reachable_message(id)) }
    delete("/messages/:id(int)") { |id| delete_message(reachable_message(id)) }

    get("/messages/:id(int)/boosts") { |id| show_frame Views.messages_boosts_boosts(message: reachable_message(id)) }

    get "/messages/:id(int)/boosts/new" do |id|
      show_frame Views.messages_boosts_new(message: reachable_message(id), user: Store::Users.find(current_user_id))
    end

    post "/messages/:id(int)/boosts" do |id|
      message = reachable_message(id)
      content = form["boost[content]"].to_s
      halt 422, {error: "encoding"} unless content.valid_encoding?

      content = content.strip
      halt 422, {error: "content"} if content.empty? || content.length > MAX_BOOST

      boost_id = Store::Messages.boost(id, current_user_id, content)
      announce(message.room.id, "boost", id, boost_id)
      redirect "/messages/#{id}/boosts", 303
    end

    delete "/messages/:id(int)/boosts/:boost(int)" do |id, boost_id|
      message = reachable_message(id)
      boost = message.boosts.find { |item| item.id == boost_id }
      not_found! if boost.nil?
      halt 403, "" unless boost.booster.id == current_user_id

      Store::Messages.unboost(id, boost_id)
      announce(message.room.id, "unboost", id, boost_id)
      turbo_streams Views.turbo_stream("remove", "boost_#{boost_id}", "")
    end

    # The page asks on every (re)connection. since: milliseconds since the epoch.
    get "/rooms/:id(int)/refresh" do |id|
      refuse_page_visit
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

    # People to start a direct room with (the picker sends query and wants JSON) or to
    # mention (the editor sends filter and wants HTML).
    get "/autocompletable/users" do
      params = query
      text = search_text((params["query"] || params["filter"]).to_s)
      room_id = query["room_id"].to_s.to_i
      not_found! if room_id > 0 && !Store::Rooms.member?(current_user_id, room_id)
      people = Store::Users.matching(text, room_id)
      if header("accept").to_s.include?("application/json")
        json people.map { |person| {"name" => Road.h(person.name), "value" => person.id, "avatar_url" => person.avatar_url, "sgid" => person.mention_sgid} }
      else
        html Views.autocompletable_users_index(users: people)
      end
    end

    get "/searches" do
      cached_page(vary: PAGE_VARY) do
        q = search_text(query["q"].to_s)
        user_id = current_user_id
        messages = Store::Messages.search(user_id, q)
        recent = Store::Messages.recent_searches(user_id)
        room_id = landing_id
        page = new_page("Search")
        page.body_class = "sidebar searches"
        page.nav = Views.searches_index_nav(query: q, count: messages.length, searches: recent)
        page.sidebar = Views.searches_index_sidebar(searches: recent)
        page.footer = Views.searches_index_footer(query: q, back: room_id > 0 ? "/rooms/#{room_id}" : "/")
        show page, Views.searches_index(messages: messages, base_url: page.base_url)
      end
    end

    post "/searches" do
      words = Store::Messages.words(search_text(form["q"].to_s)).join(" ")
      Store::Messages.record_search(current_user_id, words) unless words.empty?
      redirect "/searches?q=#{Road.query_component(words)}", 303
    end

    delete "/searches/clear" do
      Store::Messages.clear_searches(current_user_id)
      redirect "/searches", 303
    end
  end
end
