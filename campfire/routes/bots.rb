require "securerandom"
require_relative "../app"
require_relative "../content"
require_relative "../store/bots"
require_relative "../store/messages"
require_relative "../store/rooms"
require_relative "accounts"
require_relative "messages"
require_relative "users"

module Campfire
  module BotHelpers
    MAX_WEBHOOK_URL = 2000

    def bot_page(title, back)
      page = new_page(title)
      page.back = back
      page.nav = Views.link_back(back)
      page
    end

    def find_bot(id)
      bot = Store::Bots.find(id)
      not_found! if bot.nil?
      bot
    end

    def update_bot(id)
      administrator!
      find_bot(id)
      Store::Bots.update(id, bot_name, webhook_url)
      save_avatar id
      redirect "/account/bots", 303
    end

    def new_bot_key(id)
      administrator!
      find_bot(id)
      Store::Bots.new_key(id)
      redirect "/account/bots/#{id}/edit", 303
    end

    def bot_name
      name = person_name
      halt 422, {error: "name"} unless name.valid_encoding? && !name.empty? && name.length <= 100

      name
    end

    # Where jobs/webhooks.rb posts the messages this bot should hear.
    def webhook_url
      url = person_value("user[webhook_url]")
      halt 422, {error: "webhook_url"} unless url.empty? || (url.bytesize <= MAX_WEBHOOK_URL && url.match?(%r{\Ahttps?://[^\s]+\z}i))

      url
    end

    def person_value(name)
      value = stripped(form[name].to_s)
      halt 422, {error: "encoding"} unless value.valid_encoding?

      value
    end
  end

  # The bot API's answers. Only bots reach these routes: app.rb lets them pass without a session.
  module BotApiHelpers
    ROLES = %w[member administrator bot].freeze

    # The bot whose key this is, if it is in the room. A bearer token is tried first, as Rails does.
    def bot_in_room(room_id, key)
      bot_id = 0
      token = header("authorization").to_s
      bot_id = Store::Bots.authenticate(token[7, token.length].to_s.strip) if token.start_with?("Bearer ")
      bot_id = Store::Bots.authenticate(key) if bot_id.zero?
      halt 401, {error: "unauthorized"} if bot_id.zero?

      not_found! unless Store::Rooms.member?(bot_id, room_id)
      bot_id
    end

    def bot_message(room_id, id)
      message = Store::Messages.find(id)
      not_found! if message.nil? || message.room.id != room_id
      message
    end

    # The body, cleaned like a person's message.
    def bot_content
      sent = body.dup.force_encoding(Encoding::UTF_8)
      halt 422, {error: "too_large"} if sent.bytesize > Content::MAX_BYTES

      # 400, as Rails answers a body that isn't UTF-8.
      halt 400, {error: "encoding"} unless sent.valid_encoding?

      content = Content.new(sent) { |sgid| Store::Users.mentioned_name(sgid) }
      halt 422, {error: "empty"} if content.empty?

      content
    end

    # A page of 40, oldest first. Link names the next page in the same direction.
    def bot_messages(room_id, key)
      bot_in_room(room_id, key)
      before = query["before"].to_s
      after = query["after"].to_s
      messages = bot_messages_page(room_id, before, after)
      set_header "x-total-count", Store::Bots.message_count(room_id).to_s
      unless messages.empty?
        after.empty? ? older_link(messages.first) : newer_link(messages.last)
      end
      url = base_url
      json messages.map { |message| message_json(message, url) }
    end

    def bot_messages_page(room_id, before, after)
      return Store::Messages.before(bot_message(room_id, before.to_i)) unless before.empty?
      return Store::Messages.after(bot_message(room_id, after.to_i)) unless after.empty?

      Store::Messages.last_page(room_id)
    end

    def older_link(first)
      set_header "link", %(<#{base_url}#{path}?before=#{first.id}>; rel="next") if Store::Bots.earlier?(first)
    end

    def newer_link(last)
      set_header "link", %(<#{base_url}#{path}?after=#{last.id}>; rel="next") if Store::Bots.later?(last)
    end

    def bot_update(room_id, key, id)
      bot_id = bot_in_room(room_id, key)
      message = bot_message(room_id, id)
      halt 403, {error: "forbidden"} unless message.creator.id == bot_id

      content = bot_content
      Store::Messages.update(id, content.html, content.text)
      announce(room_id, "update", id)
      json message_json(Store::Messages.find(id), base_url)
    end

    def bot_delete(room_id, key, id)
      bot_id = bot_in_room(room_id, key)
      message = bot_message(room_id, id)
      halt 403, {error: "forbidden"} unless message.creator.id == bot_id

      Store::Messages.delete(id, room_id)
      announce(room_id, "delete", id)
      halt 204
    end

    def bot_boost(room_id, key, id)
      bot_id = bot_in_room(room_id, key)
      message = bot_message(room_id, id)
      sent = body.dup.force_encoding(Encoding::UTF_8)
      halt 400, {error: "encoding"} unless sent.valid_encoding?

      content = sent.strip
      halt 422, {error: "content"} if content.empty? || content.length > App::MAX_BOOST

      boost_id = Store::Messages.boost(id, bot_id, content)
      announce(room_id, "boost", id, boost_id)
      status 201
      json boost_json(Store::Bots.boost(boost_id), message, base_url)
    end

    def bot_unboost(room_id, key, id, boost_id)
      bot_id = bot_in_room(room_id, key)
      bot_message(room_id, id)
      boost = Store::Bots.boost(boost_id)
      not_found! if boost.nil? || boost["message_id"].to_i != id || boost["booster_id"].to_i != bot_id
      Store::Messages.unboost(id, boost_id)
      announce(room_id, "unboost", id, boost_id)
      halt 204
    end

    # The JSON Rails' jbuilder views write.
    def person_json(person, url)
      {"id" => person.id, "name" => person.name, "role" => ROLES[person.role].to_s, "avatar_url" => "#{url}#{person.avatar_url}"}
    end

    def message_json(message, url)
      {"id" => message.id, "created_at" => json_time(message.created_at),
       "body" => {"plain_text" => message.plain_text, "html" => message.body},
       "creator" => person_json(message.creator, url), "room" => {"id" => message.room.id}, "url" => "#{url}#{message.path}"}
    end

    def boost_json(row, message, url)
      {"id" => row["id"].to_i, "content" => row["content"].to_s, "created_at" => json_time(row["created_at"].to_s),
       "booster" => person_json(Store::Users.find(row["booster_id"].to_i), url),
       "message" => {"id" => message.id, "url" => "#{url}#{message.path}"}}
    end

    # "2026-01-02 03:04:05.678901" as Rails writes times in JSON: "2026-01-02T03:04:05.678Z".
    def json_time(text) = text.length < 19 ? "" : "#{text[0, 10]}T#{text[11, 8]}.#{text[20, 3].to_s.ljust(3, "0")}Z"
  end

  class App < Road
    extend BotHelpers
    extend BotApiHelpers

    get "/account/bots" do
      administrator!
      page = bot_page("Chat bots", "/account/edit")
      show page, Views.accounts_bots_index(bots: Store::Bots.all, base_url: page.base_url)
    end

    get "/account/bots/new" do
      administrator!
      show bot_page("New chat bot", "/account/bots"), Views.accounts_bots_new(bot: UI::Person.new(role: UI::Person::BOT))
    end

    post "/account/bots", max_body: MAX_AVATAR_BODY do
      administrator!
      id = Store::Bots.create(bot_name, webhook_url)
      save_avatar id
      redirect "/account/bots", 303
    end

    get "/account/bots/:id(int)/edit" do |id|
      administrator!
      show bot_page("Edit bot", "/account/bots"), Views.accounts_bots_edit(bot: find_bot(id))
    end

    patch("/account/bots/:id(int)", max_body: MAX_AVATAR_BODY) { |id| update_bot(id) }
    put("/account/bots/:id(int)", max_body: MAX_AVATAR_BODY) { |id| update_bot(id) }
    patch("/account/bots/:id(int)/key") { |id| new_bot_key(id) }
    put("/account/bots/:id(int)/key") { |id| new_bot_key(id) }

    delete "/account/bots/:id(int)" do |id|
      administrator!
      find_bot(id)
      Store::Bots.remove(id)
      redirect "/account/bots", 303
    end

    # The bot API, like Rails' Messages::ByBotsController and Messages::Boosts::ByBotsController.
    # The key comes in the path or, ahead of it, as a bearer token (then the path says "bot").
    # A bot changes only its own messages and boosts, in rooms it is in. It gets no session.
    get("/rooms/:id(int)/:bot_key/messages") { |id, key| bot_messages(id, key) }

    # What a bot sends: the body is the message, as text or HTML.
    post "/rooms/:id(int)/:bot_key/messages", max_body: MAX_MESSAGE_BODY do |id, key|
      bot_id = bot_in_room(id, key)
      halt 415, {error: "text_only"} if header("content-type").to_s.downcase.start_with?("multipart/")

      content = bot_content
      posted = Store::Messages.create(id, bot_id, SecureRandom.uuid, content.html, content.text)
      Cable::Live.message_created(id, posted.id, posted.created_at)
      status 201
      set_header "location", "#{base_url}/rooms/#{id}/messages/#{posted.id}"
      text ""
    end

    patch("/rooms/:room(int)/:bot_key/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |room, key, id| bot_update(room, key, id) }
    put("/rooms/:room(int)/:bot_key/messages/:id(int)", max_body: MAX_MESSAGE_BODY) { |room, key, id| bot_update(room, key, id) }
    delete("/rooms/:room(int)/:bot_key/messages/:id(int)") { |room, key, id| bot_delete(room, key, id) }
    post("/rooms/:room(int)/:bot_key/messages/:id(int)/boosts") { |room, key, id| bot_boost(room, key, id) }
    delete("/rooms/:room(int)/:bot_key/messages/:id(int)/boosts/:boost(int)") { |room, key, id, boost| bot_unboost(room, key, id, boost) }
  end
end
