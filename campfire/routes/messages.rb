require "securerandom"
require_relative "../app"
require_relative "../cable/live"
require_relative "../content"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/rooms"
require_relative "../store/messages"
require_relative "../store/searches"

module Campfire
  module MessageHelpers
    MAX_QUERY = 500

    def reachable_message(id) = Store::Messages.find_for(current_user_id, id) || not_found!

    def room_message(room_id, id)
      message = reachable_message(id)
      not_found! unless message.room.id == room_id
      message
    end

    def allow_change!(message)
      Store::Users.find(current_user_id).can_administer?(message.creator.id) or halt 403, ""
    end

    def show_message(message) = show_frame(Views.messages_message(message: message, base_url: base_url))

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
      turbo_streams Views.turbo_stream(action: "remove", target: "message_#{message.id}")
    end

    def post_message(room_id)
      user_id = current_user_id
      room = Store::Rooms.find_for(user_id, room_id)
      if room.nil?
        status 404
        return html Views.messages_room_not_found
      end
      file = upload("message[attachment]") || upload("attachment")
      message = file ? post_file(room, user_id, posted_id, file) : post_text(room, user_id, posted_id)
      turbo_streams Views.turbo_stream(action: "append", target: "messages_room_#{room_id}",
        content: Views.messages_message(message: message, base_url: base_url))
    end

    def posted_id
      id = form["message[client_message_id]"].to_s
      halt 422, {error: "client_message_id"} if id.bytesize > 128 || !id.valid_encoding?

      id.empty? ? SecureRandom.uuid : id
    end

    def post_file(room, user_id, client_id, file)
      posted = Store::Messages.create_attachment(room.id, user_id, client_id, Store.files.stage(file))
      Media.prepare_thumbnail(posted.blob) if posted.created
      Cable::Live.message_created(room.id, posted.id, posted.created_at) if posted.created
      Store::Messages.find(posted.id)
    rescue SpinStorage::TooLarge
      halt 413, {error: "too_large"}
    end

    def post_text(room, user_id, client_id)
      content = submitted_content
      posted = Store::Messages.create(room.id, user_id, client_id, content.html, content.text, room.direct?)
      return Store::Messages.find(posted.id) unless posted.created

      Cable::Live.message_created(room.id, posted.id, posted.created_at)
      UI::Message.new(id: posted.id, client_message_id: client_id, body: content.html, plain_text: content.text,
        created_at: posted.created_at, updated_at: posted.created_at, creator: Store::Users.find(user_id), room: room)
    end

    def submitted_content
      body = form["message[body]"].to_s
      halt 422, {error: "too_large"} if body.bytesize > Content::MAX_BYTES
      body.dup.force_encoding(Encoding::UTF_8).valid_encoding? or halt 422, {error: "encoding"}

      content = Content.new(body) { |sgid| Store::Users.mentioned_name(sgid) }
      halt 422, {error: "empty"} if content.empty?

      content
    rescue Error
      halt 422, {error: "nested"}
    end

    def messages_page(room_id)
      before = query["before"].to_s
      return Store::Messages.before(yield(before.to_i)) unless before.empty?

      after = query["after"].to_s
      after.empty? ? Store::Messages.last_page(room_id) : Store::Messages.after(yield(after.to_i))
    end

    def messages_page_ids(room_id)
      before = query["before"].to_s
      unless before.empty?
        ids = Store::Messages.before_ids(room_id, before.to_i)
        not_found! if ids.nil?
        return ids
      end

      after = query["after"].to_s
      return Store::Messages.last_page_ids(room_id) if after.empty?

      ids = Store::Messages.after_ids(room_id, after.to_i)
      not_found! if ids.nil?
      ids
    end

    def search_text(value) = value.valid_encoding? ? value[0, MAX_QUERY].to_s : ""
    def announce(room_id, kind, message_id, boost_id = 0) = Cable::Live.message_changed(room_id, kind, message_id, boost_id)
  end

  class App < Road
    extend MessageHelpers

    MAX_MESSAGE_BODY = 320 * 1024
    MAX_BOOST = 16

    post("/rooms/:id(int)/messages", max_body: Store::Files::MAX_BODY_BYTES) { |id| post_message(id) }

    get "/rooms/:id(int)/messages", on: Store.backend.pages_on do |id|
      not_found! unless member?(id)
      cached_page(etag: true, vary: PAGE_VARY, version: seen_version) do
        Store::ReadCache.pinned do |version|
          ids = messages_page_ids(id)
          halt 204 if ids.empty?

          revalidated
          html render_message_ids(ids, base_url, version)
        end
      end
    end

    get("/rooms/:room(int)/messages/:id(int)") { |room, id| show_message(room_message(room, id)) }
    get("/rooms/:room(int)/messages/:id(int)/edit") { |room, id| edit_message(room_message(room, id)) }
    update("/rooms/:room(int)/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |room, id| update_message(room_message(room, id)) }
    delete("/rooms/:room(int)/messages/:id(int)") { |room, id| delete_message(room_message(room, id)) }

    get("/messages/:id(int)") { |id| show_message(reachable_message(id)) }
    get("/messages/:id(int)/edit") { |id| edit_message(reachable_message(id)) }
    update("/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |id| update_message(reachable_message(id)) }
    delete("/messages/:id(int)") { |id| delete_message(reachable_message(id)) }

    get("/messages/:id(int)/boosts") { |id| show_frame Views.messages_boosts_boosts(message: reachable_message(id)) }
    get("/messages/:id(int)/boosts/new") { |id| show_frame Views.messages_boosts_new(message: reachable_message(id), user: Store::Users.find(current_user_id)) }

    post "/messages/:id(int)/boosts" do |id|
      message = reachable_message(id)
      content = form["boost[content]"].to_s
      content.valid_encoding? or halt 422, {error: "encoding"}

      content = content.strip
      halt 422, {error: "content"} if content.empty? || content.length > MAX_BOOST

      announce(message.room.id, "boost", id, Store::Messages.boost(id, current_user_id, content))
      redirect "/messages/#{id}/boosts", 303
    end

    delete "/messages/:id(int)/boosts/:boost(int)" do |id, boost_id|
      message = reachable_message(id)
      boost = message.boosts.find { |item| item.id == boost_id }
      not_found! if boost.nil?
      boost.booster.id == current_user_id or halt 403, ""

      Store::Messages.unboost(id, boost_id)
      announce(message.room.id, "unboost", id, boost_id)
      turbo_streams Views.turbo_stream(action: "remove", target: "boost_#{boost_id}")
    end

    get "/rooms/:id(int)/refresh" do |id|
      refuse_page_visit
      not_found! unless Store::Rooms.member?(current_user_id, id)
      since = UI::Clock.database(query["since"].to_s.to_i)
      url = base_url
      created = Store::Messages.created_since(id, since)
      streams = +""
      streams << Views.turbo_stream(action: "append", target: "messages_room_#{id}", content: Views.messages_list(created, url)) unless created.empty?
      Store::Messages.updated_since(id, since).each do |message|
        streams << Views.turbo_stream(action: "replace", target: "message_#{message.id}",
          content: Views.messages_message(message: message, base_url: url))
      end
      turbo_streams streams
    end

    get "/autocompletable/users" do
      params = query
      text = search_text((params["query"] || params["filter"]).to_s)
      room_id = params["room_id"].to_s.to_i
      not_found! if room_id > 0 && !Store::Rooms.member?(current_user_id, room_id)
      people = Store::Users.matching(text, room_id)
      if header("accept").to_s.include?("application/json")
        json people.map { |p| {"name" => Road.h(p.name), "value" => p.id, "avatar_url" => p.avatar_url, "sgid" => p.mention_sgid} }
      else
        html Views.autocompletable_users_index(users: people)
      end
    end

    get "/searches" do
      cached_page(vary: PAGE_VARY, version: seen_version) do
        q = search_text(query["q"].to_s)
        user_id = current_user_id
        Store::ReadCache.pinned do |version|
          ids = Store::Searches.search_ids(user_id, q)
          recent = Store::Searches.recent(user_id)
          room_id = landing_id
          page = new_page("Search")
          page.body_class = "sidebar searches"
          page.nav = Views.searches_index_nav(query: q, count: ids.length, searches: recent)
          page.sidebar = Views.searches_index_sidebar(searches: recent)
          page.footer = Views.searches_index_footer(query: q, back: room_id > 0 ? "/rooms/#{room_id}" : "/")
          show page, Views.searches_index(messages: [], base_url: page.base_url, rendered: render_message_ids(ids, page.base_url, version))
        end
      end
    end

    post "/searches" do
      words = Store::Searches.words(search_text(form["q"].to_s)).join(" ")
      Store::Searches.record(current_user_id, words) unless words.empty?
      redirect "/searches?q=#{Road.query_component(words)}", 303
    end

    delete "/searches/clear" do
      Store::Searches.clear(current_user_id)
      redirect "/searches", 303
    end
  end
end
