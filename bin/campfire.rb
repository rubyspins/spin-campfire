# campfire          prepare the database, then serve (PORT, BIND, WORKERS, THREADS)
# campfire migrate  prepare the database and exit

# String literals are frozen, as they always are in Spinel. bin/campfire-cruby passes the flag.
if RUBY_ENGINE == "ruby"
  abort "campfire: run CRuby with --enable-frozen-string-literal" unless "".frozen?
end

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
# Road at ROAD_REV has no road/threads.rb beside road/server.rb, so load it from lib/.
require_relative "../vendor/road/lib/road/threads"

Campfire::Store.prepare
Campfire::Jobs::WebhookQueue.prepare
Campfire::UI::RichText.people = Campfire::Store::People.new
exit if ARGV.first == "migrate"
Campfire::Store::Presence.reset
Campfire::Store.close
server = Road::Server.from_env(Campfire::App.handler)
# Chat bots' webhooks and push notifications, in the server's jobs process: a slow bot or
# push service never holds up a request.
server.every(0.5) { Campfire::Jobs::Webhooks.work }
server.run
