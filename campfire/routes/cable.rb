# frozen_string_literal: true

require_relative "../app"
require_relative "../cable/connection"

module Campfire
  class App < Road
    # A socket carries the session cookie from any site that opens one, and browsers say
    # which in Origin.
    get "/cable" do
      origin = header("origin").to_s
      halt 403, {error: "cross_site"} unless origin.empty? || origin == base_url
      websocket(Cable::Connection.new(current_user_id, session["token"].to_s, base_url), protocols: [Cable::Connection::PROTOCOL])
    end
  end
end
