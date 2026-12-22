require_relative "../app"
require_relative "../cable/live"
require_relative "../store/rooms"
require_relative "../store/messages"

module Campfire
  module RoomHelpers
    LAST_ROOM = "last_room"
    NAME_LENGTH = 100

    def member_room(id) = Store::Rooms.find_for(current_user_id, id) || not_found!

    def shared_room(id)
      room = member_room(id)
      not_found! if room.direct?
      room
    end

    def landing_id = Store::Rooms.landing_id(current_user_id, cookie(LAST_ROOM).to_s.to_i)

    def show_room(id, message_id)
      user_id = current_user_id
      room_not_found unless member?(id)
      set_cookie LAST_ROOM, id.to_s, max_age: 31_536_000
      cached_page(etag: true, vary: PAGE_VARY, version: seen_version) do
        Store::ReadCache.pinned do |version|
          room = Store::Rooms.find_for(user_id, id)
          room_not_found if room.nil?
          room_page(room, Store::Messages.around_ids(id, message_id), version)
        end
      end
    end

    def room_not_found
      session["alert"] = "Room not found or inaccessible"
      redirect "/"
    end

    def room_page(room, message_ids, version)
      page = new_page(room.name)
      page.title = room.display_name(page.user)
      page.body_class = "sidebar"
      page.head = Views.rooms_show_head(room: room)
      page.nav = Views.rooms_show_nav(page: page, room: room)
      page.sidebar = Views.users_sidebars_placeholder
      page.footer = Views.rooms_show_composer(room: room)
      welcome = message_ids.length < Store::Messages::PAGE && room.id == Store::Rooms.original_id
      rendered = render_message_ids(message_ids, page.base_url, version)
      revalidated
      show(page, Views.rooms_show(page: page, room: room, messages: [], welcome: welcome, rendered: rendered))
    end

    def render_message_ids(ids, viewer_url, version)
      loader = ->(missing) { Store::Messages.by_ids(missing) }
      check = -> { Store::ReadCache.version }
      Views.messages_list_by_ids(ids, viewer_url, version, loader, check)
    end

    def allow_new_room!(page) = (halt 403, "" if page.account.admins_create_rooms && !page.user.administrator?)

    def show_new_room(type)
      page = back_page("New chat room", "/")
      allow_new_room!(page)
      room = UI::Room.new(name: "New room", type: type, creator_id: page.user.id)
      users = Store::Users.active
      view = if type == Store::Rooms::OPEN
               Views.rooms_opens_new(page: page, room: room, users: users)
             else
               Views.rooms_closeds_new(page: page, room: room, users: users)
             end
      show page, view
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
      user.can_administer?(room.creator_id) or halt 403, ""

      change = Store::Rooms.update(id, type, room_name, user.id, user_ids)
      Cable::Live.room_changed(id)
      redirect change.lost.include?(user.id) ? "/" : "/rooms/#{id}", 303
    end

    def delete_room(room)
      halt 403, "" unless room.direct? || new_page("").user.can_administer?(room.creator_id)

      Store::Rooms.delete(room.id, current_user_id)
      Cable::Live.room_changed(room.id)
      redirect "/", 303
    end

    def room_name
      name = form["room[name]"].to_s
      name.valid_encoding? or halt 422, {error: "encoding"}

      name = name.strip
      halt 422, {error: "name"} if name.empty? || name.length > NAME_LENGTH

      name
    end

    def user_ids = param_values("user_ids[]").filter_map { |value| value.to_i if value.match?(/\A\d{1,18}\z/) }.uniq
  end

  class App < Road
    extend RoomHelpers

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
    # On SQLite the pages people open most run on the event loop: a kept page takes less time
    # than the trip to a pool thread, and building one is a few indexed reads.
    get("/rooms/:id(int)", on: Store.backend.pages_on) { |id| show_room(id, 0) }

    get "/rooms/:id(int)/:at" do |id, at|
      not_found! unless at.match?(/\A@\d{1,18}\z/)
      show_room(id, at.delete_prefix("@").to_i)
    end

    get("/rooms/:id(int)/settings") { |id| redirect "/rooms/#{member_room(id).kind}/#{id}/edit" }
    delete("/rooms/:id(int)") { |id| delete_room(member_room(id)) }
    get("/rooms/:id(int)/involvement") { |id| show_frame Views.rooms_involvements_show(room: member_room(id)) }

    put "/rooms/:id(int)/involvement" do |id|
      member_room(id)
      value = (query["involvement"] || form["involvement"]).to_s
      UI::Room::INVOLVEMENTS.include?(value) or halt 422, {error: "involvement"}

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

    get "/rooms/opens/:id(int)/edit" do |id|
      room = shared_room(id).as(Store::Rooms::OPEN)
      page = back_page("Edit settings for #{room.name}", "/rooms/#{id}")
      show page, Views.rooms_opens_edit(page: page, room: room, users: Store::Users.active)
    end

    get "/rooms/closeds/:id(int)/edit" do |id|
      room = shared_room(id).as(Store::Rooms::CLOSED)
      page = back_page("Edit settings for #{room.name}", "/rooms/#{id}")
      members = Store::Rooms.member_ids(id)
      selected, unselected = Store::Users.active.partition { |person| members.include?(person.id) }
      show page, Views.rooms_closeds_edit(page: page, room: room, selected: selected, unselected: unselected)
    end

    get "/rooms/directs/:id(int)/edit" do |id|
      room = member_room(id)
      not_found! unless room.direct?
      page = back_page("", "/rooms/#{id}")
      page.title = "Edit settings for #{room.display_name(page.user)}"
      show page, Views.rooms_directs_edit(page: page, room: room)
    end

    update("/rooms/opens/:id(int)", max_body: MAX_ROOM_BODY) { |id| update_room(id, Store::Rooms::OPEN) }
    update("/rooms/closeds/:id(int)", max_body: MAX_ROOM_BODY) { |id| update_room(id, Store::Rooms::CLOSED) }
    delete "/rooms/directs/:id(int)" do |id|
      room = member_room(id)
      not_found! unless room.direct?
      delete_room(room)
    end

    get "/users/me/sidebar", on: Store.backend.pages_on do
      cached_page(vary: PAGE_VARY, version: seen_version) do
        Store::ReadCache.pinned do
          page = new_page("Campfire")
          id = page.user.id
          sidebar = Views.users_sidebars_show(page: page, directs: Store::Rooms.directs(id), shared: Store::Rooms.shared(id), people: Store::Rooms.suggestions(id))
          header("turbo-frame").to_s.empty? ? show(page, sidebar) : html(sidebar)
        end
      end
    end
  end
end
