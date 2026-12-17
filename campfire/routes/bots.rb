# frozen_string_literal: true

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

  class App < Road
    extend BotHelpers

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
      show bot_page("Edit chat bot", "/account/bots"), Views.accounts_bots_edit(bot: find_bot(id))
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

    # What a bot sends: the body is the message, as text or HTML, like Rails' ByBotsController.
    # The key in the path is the only credential, and this is the only route it opens.
    post "/rooms/:id(int)/:bot_key/messages", max_body: MAX_MESSAGE_BODY do |id, key|
      bot_id = Store::Bots.authenticate(key)
      halt 401, {error: "unauthorized"} if bot_id.zero?
      not_found! unless Store::Rooms.member?(bot_id, id)
      halt 415, {error: "text_only"} if header("content-type").to_s.downcase.start_with?("multipart/")
      sent = body.dup.force_encoding(Encoding::UTF_8)
      halt 422, {error: "too_large"} if sent.bytesize > Content::MAX_BYTES
      halt 422, {error: "encoding"} unless sent.valid_encoding?
      content = Content.new(sent) { |sgid| Store::Users.mentioned_name(sgid) }
      halt 422, {error: "empty"} if content.empty?
      posted = Store::Messages.create(id, bot_id, SecureRandom.uuid, content.html, content.text)
      announce(id, "create", posted.id)
      status 201
      set_header "location", "#{base_url}/rooms/#{id}/messages/#{posted.id}"
      text ""
    end
  end
end
