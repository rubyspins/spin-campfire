# frozen_string_literal: true

require_relative "../app"
require_relative "../cable/live"
require_relative "../store/rooms"
require_relative "../store/messages"

module Campfire
  module RoomHelpers
    LAST_ROOM = "last_room"
    NAME_LENGTH = 100

    # The room as the signed-in user sees it. 404 for everyone outside it.
    def member_room(id)
      room = Store::Rooms.find_for(current_user_id, id)
      not_found! if room.nil?
      room
    end

    def shared_room(id)
      room = member_room(id)
      not_found! if room.direct?
      room
    end

    # The room to go back to, or 0.
    def landing_id = Store::Rooms.landing_id(current_user_id, cookie(LAST_ROOM).to_s.to_i)

    def show_room(id, message_id)
      user_id = current_user_id
      unless Store::Rooms.member?(user_id, id)
        session["alert"] = "Room not found or inaccessible"
        redirect "/"
      end
      set_cookie LAST_ROOM, id.to_s, max_age: 31_536_000
      cached_page(etag: true, vary: PAGE_VARY) do
        room = Store::Rooms.find_for(user_id, id)
        if room.nil?
          session["alert"] = "Room not found or inaccessible"
          redirect "/"
        end
        messages = Store::Messages.around(id, message_id)
        page = new_page(room.name)
        page.title = room.display_name(page.user)
        page.body_class = "sidebar"
        page.head = Views.rooms_show_head(room: room)
        page.nav = Views.rooms_show_nav(page: page, room: room)
        page.sidebar = Views.users_sidebars_placeholder
        page.footer = Views.rooms_show_composer(room: room)
        welcome = id == Store::Rooms.original_id && messages.length < Store::Messages::PAGE
        revalidated
        show(page, Views.rooms_show(page: page, room: room, messages: messages, welcome: welcome))
      end
    end

    def room_form_page(title, back)
      page = new_page(title)
      page.back = back
      page.nav = Views.link_back(back)
      page
    end

    def allow_new_room!(page)
      halt 403, "" if page.account.admins_create_rooms && !page.user.administrator?
    end

    def show_new_room(type)
      page = room_form_page("New chat room", "/")
      allow_new_room!(page)
      room = UI::Room.new(name: "New room", type: type, creator_id: page.user.id)
      users = Store::Users.active
      show page, type == Store::Rooms::OPEN ? Views.rooms_opens_new(page: page, room: room, users: users) : Views.rooms_closeds_new(page: page, room: room, users: users)
    end

    def create_room(type)
      allow_new_room!(new_page(""))
      change = Store::Rooms.create(type, room_name, current_user_id, user_ids)
      Cable::Live.room_changed(change.room_id)
      redirect "/rooms/#{change.room_id}", 303
    end

    def update_room(id, type)
      user = new_page("").user
      room = shared_room(id)
      halt 403, "" unless user.can_administer?(room.creator_id)
      change = Store::Rooms.update(id, type, room_name, user.id, user_ids)
      Cable::Live.room_changed(id)
      redirect change.lost.include?(user.id) ? "/" : "/rooms/#{id}", 303
    end

    def room_name
      name = form["room[name]"].to_s
      halt 422, {error: "encoding"} unless name.valid_encoding?
      name = name.strip
      halt 422, {error: "name"} if name.empty? || name.length > NAME_LENGTH
      name
    end

    # Every user_ids[] in the body and the query. form and query keep only the last one.
    def user_ids
      "#{body}&#{req.query_string}".split("&").filter_map { |pair|
        key, value = pair.split("=", 2)
        value.to_i if Road.unescape(key.to_s) == "user_ids[]" && value.to_s.match?(/\A\d{1,18}\z/)
      }.uniq
    end
  end

  class App < Road
    extend RoomHelpers

    # Room for a few thousand user_ids[].
    MAX_ROOM_BODY = 256 * 1024

    get "/" do
      room_id = landing_id
      redirect "/rooms/#{room_id}" if room_id > 0
      page = new_page("No rooms yet")
      page.body_class = "sidebar"
      page.sidebar = Views.users_sidebars_placeholder
      show page, Views.welcome_show(user: page.user)
    end

    get("/rooms") { redirect "/" }
    get("/rooms/:id(int)") { |id| show_room(id, 0) }

    # /rooms/1/@23 opens the room at a message. Road's parameters are whole segments.
    get "/rooms/:id(int)/:at" do |id, at|
      not_found! unless at.match?(/\A@\d{1,18}\z/)
      show_room(id, at.delete_prefix("@").to_i)
    end

    get "/rooms/:id(int)/settings" do |id|
      room = member_room(id)
      redirect "/rooms/#{room.kind}/#{id}/edit"
    end

    delete "/rooms/:id(int)" do |id|
      room = member_room(id)
      halt 403, "" unless room.direct? || new_page("").user.can_administer?(room.creator_id)
      Store::Rooms.delete(id, current_user_id)
      Cable::Live.room_changed(id)
      redirect "/", 303
    end

    get "/rooms/:id(int)/involvement" do |id|
      room = member_room(id)
      show_frame Views.rooms_involvements_show(room: room)
    end

    put "/rooms/:id(int)/involvement" do |id|
      member_room(id)
      value = (query["involvement"] || form["involvement"]).to_s
      halt 422, {error: "involvement"} unless UI::Room::INVOLVEMENTS.include?(value)
      Store::Rooms.set_involvement(current_user_id, id, value)
      Cable::Live.sidebar_changed(current_user_id, id)
      redirect "/rooms/#{id}/involvement", 303
    end

    get("/rooms/opens/new") { show_new_room(Store::Rooms::OPEN) }
    get("/rooms/closeds/new") { show_new_room(Store::Rooms::CLOSED) }
    get("/rooms/directs/new") { show_frame Views.rooms_directs_new }

    post("/rooms/opens", max_body: MAX_ROOM_BODY) { create_room(Store::Rooms::OPEN) }
    post("/rooms/closeds", max_body: MAX_ROOM_BODY) { create_room(Store::Rooms::CLOSED) }
    post "/rooms/directs", max_body: MAX_ROOM_BODY do
      change = Store::Rooms.start_direct(current_user_id, user_ids)
      Cable::Live.room_changed(change.room_id) unless change.gained.empty?
      redirect "/rooms/#{change.room_id}", 303
    end

    get("/rooms/opens/:id(int)") { |id| redirect "/rooms/#{id}" }
    get("/rooms/closeds/:id(int)") { |id| redirect "/rooms/#{id}" }
    get("/rooms/directs/:id(int)") { |id| redirect "/rooms/#{id}" }

    # Either form opens for either kind of shared room: that is how one becomes the other.
    get "/rooms/opens/:id(int)/edit" do |id|
      room = shared_room(id).as(Store::Rooms::OPEN)
      page = room_form_page("Edit settings for #{room.name}", "/rooms/#{id}")
      show page, Views.rooms_opens_edit(page: page, room: room, users: Store::Users.active)
    end

    get "/rooms/closeds/:id(int)/edit" do |id|
      room = shared_room(id).as(Store::Rooms::CLOSED)
      page = room_form_page("Edit settings for #{room.name}", "/rooms/#{id}")
      members = Store::Rooms.member_ids(id)
      selected, unselected = Store::Users.active.partition { |person| members.include?(person.id) }
      show page, Views.rooms_closeds_edit(page: page, room: room, selected: selected, unselected: unselected)
    end

    get "/rooms/directs/:id(int)/edit" do |id|
      room = member_room(id)
      not_found! unless room.direct?
      page = room_form_page("", "/rooms/#{id}")
      page.title = "Edit settings for #{room.display_name(page.user)}"
      show page, Views.rooms_directs_edit(page: page, room: room)
    end

    patch("/rooms/opens/:id(int)", max_body: MAX_ROOM_BODY) { |id| update_room(id, Store::Rooms::OPEN) }
    put("/rooms/opens/:id(int)", max_body: MAX_ROOM_BODY) { |id| update_room(id, Store::Rooms::OPEN) }
    patch("/rooms/closeds/:id(int)", max_body: MAX_ROOM_BODY) { |id| update_room(id, Store::Rooms::CLOSED) }
    put("/rooms/closeds/:id(int)", max_body: MAX_ROOM_BODY) { |id| update_room(id, Store::Rooms::CLOSED) }

    # Anyone in a direct room may delete it.
    delete "/rooms/directs/:id(int)" do |id|
      room = member_room(id)
      not_found! unless room.direct?
      Store::Rooms.delete(id, current_user_id)
      Cable::Live.room_changed(id)
      redirect "/", 303
    end

    get "/users/me/sidebar" do
      cached_page(vary: PAGE_VARY) do
        page = new_page("Campfire")
        id = page.user.id
        sidebar = Views.users_sidebars_show(page: page, directs: Store::Rooms.directs(id), shared: Store::Rooms.shared(id), people: Store::Rooms.suggestions(id))
        # Alone for the frame that loads it; a whole page when opened directly, as in Rails.
        header("turbo-frame").to_s.empty? ? show(page, sidebar) : html(sidebar)
      end
    end
  end
end
