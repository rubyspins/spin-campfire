# frozen_string_literal: true

require_relative "../app"
require_relative "../cable/connection"

module Campfire
  class App < Road
    get "/cable" do
      websocket(Cable::Connection.new(current_user_id, base_url))
      set_header "sec-websocket-protocol", Cable::Connection::PROTOCOL
      nil
    end
  end
end
