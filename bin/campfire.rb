# campfire [migrate]
if (RUBY_ENGINE == "ruby") && !"".frozen?
  abort "campfire: run CRuby with --enable-frozen-string-literal"
end

require "road/threads"
require_relative "../campfire/routes/sessions"
require_relative "../campfire/routes/accounts"
require_relative "../campfire/routes/rooms"
require_relative "../campfire/routes/messages"
require_relative "../campfire/routes/media"
require_relative "../campfire/routes/users"
require_relative "../campfire/routes/settings"
require_relative "../campfire/routes/bots"
require_relative "../campfire/routes/cable"
require_relative "../campfire/routes/frontend"
require_relative "../campfire/routes/push"
require_relative "../campfire/jobs/webhooks"
require_relative "../campfire/routes/unfurl"

Campfire::Store.prepare
Campfire::Jobs::WebhookQueue.prepare
Campfire::UI::RichText.people = Campfire::Store::People.new
exit if ARGV.first == "migrate"
Campfire::Store::Presence.reset
Campfire::Store.close
server = Road::Server.from_env(Campfire::App.handler)
server.cached_get("/assets/") do |request, response|
  file = request.path.delete_prefix("/assets/")
  !file.include?("%") && Campfire::App::ASSETS.serve_cached(file, request, response)
end
server.cached_get("/users/") { |request, response| Campfire::App.cached_avatar(request, response) }
# Pages kept by cached_page, answered from the event loop. Each lookup repeats its
# route's access check against one version read; a commit empties the page cache, so a
# dropped membership or an expired session is refused on the next request.
server.cached_get("/users/me/sidebar") { |request, response| Campfire::App.cached_reader_page(request, response) }
server.cached_get("/searches") { |request, response| Campfire::App.cached_reader_page(request, response) }
server.cached_get("/rooms/") { |request, response| Campfire::App.cached_room_page(request, response) }
server.every(0.5) { Campfire::Jobs::Webhooks.work }
server.run
