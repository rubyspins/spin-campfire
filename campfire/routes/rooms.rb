# frozen_string_literal: true

require_relative "../app"
require_relative "../store/rooms"
require_relative "../store/messages"

module Campfire
  class App < Road
    get "/" do
      row = Store.row("SELECT room_id FROM memberships WHERE user_id = ? ORDER BY room_id LIMIT 1", [current_user_id])
      not_found! if row.nil?
      redirect "/rooms/#{row["room_id"]}"
    end

    get "/rooms/:id(int)" do |id|
      room = Store::Rooms.find_for(current_user_id, id)
      not_found! if room.nil?
      page room["name"].to_s, Views.rooms_show(room: room, messages: Store::Messages.last_page(id))
    end
  end
end
