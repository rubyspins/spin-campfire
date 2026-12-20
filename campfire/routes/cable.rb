require_relative "../app"
require_relative "../cable/connection"

module Campfire
  class App < Road
    # A socket carries the session cookie from any site that opens one, and browsers say
    # which in Origin.
    get "/cable" do
      cable(Cable::Connection.new(current_user_id, session["token"].to_s, base_url), origin: base_url)
    end
  end
end
