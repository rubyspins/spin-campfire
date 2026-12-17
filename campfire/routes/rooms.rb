# frozen_string_literal: true

require_relative "../app"
require_relative "../store/rooms"
require_relative "../store/messages"

module Campfire
  class App < Road
    get "/" do
      room_id = Store::Rooms.first_id_for(current_user_id)
      redirect "/rooms/#{room_id}" if room_id > 0
      page = new_page("No rooms yet")
      page.body_class = "sidebar"
      page.sidebar = Views.users_sidebars_placeholder
      show page, Views.welcome_show(user: page.user)
    end

    get "/rooms/:id(int)" do |id|
      room = Store::Rooms.find_for(current_user_id, id)
      not_found! if room.nil?
      messages = Store::Messages.last_page(id)
      page = new_page(room.name)
      page.title = room.display_name(page.user)
      page.body_class = "sidebar"
      page.head = Views.rooms_show_head(room: room)
      page.nav = Views.rooms_show_nav(page: page, room: room)
      page.sidebar = Views.users_sidebars_placeholder
      page.footer = Views.rooms_show_composer(room: room)
      welcome = id == Store::Rooms.original_id && messages.length < Store::Messages::PAGE
      show page, Views.rooms_show(page: page, room: room, messages: messages, welcome: welcome)
    end

    get "/users/me/sidebar" do
      page = new_page("Campfire")
      directs, shared = Store::Rooms.sidebar(page.user.id).partition { |room| room.direct? }
      people = Store::Rooms.suggestions(page.user.id, [20 - directs.length, 0].max)
      html Views.users_sidebars_show(page: page, directs: directs, shared: shared, people: people)
    end
  end
end
