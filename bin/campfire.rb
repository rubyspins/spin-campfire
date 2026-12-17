# frozen_string_literal: true

# campfire          prepare the database, then serve (PORT, BIND, WORKERS)
# campfire migrate  prepare the database and exit
require_relative "../campfire/routes/sessions"
require_relative "../campfire/routes/accounts"
require_relative "../campfire/routes/rooms"
require_relative "../campfire/routes/messages"
require_relative "../campfire/routes/media"
require_relative "../campfire/routes/cable"
require_relative "../campfire/routes/frontend"

Campfire::Store.prepare
Campfire::UI::RichText.people = Campfire::Store::People.new
Road::Server.from_env(Campfire::App.handler).run unless ARGV.first == "migrate"
