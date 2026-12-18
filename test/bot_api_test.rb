# frozen_string_literal: true

require "json"
require "securerandom"
require "test_helper"

# The bot API beside posting: reading, editing and deleting messages, and boosts.
class BotApiTest < CampfireTest
  def setup
    name = "apiadmin#{SecureRandom.hex(4)}"
    person(name, role: 1)
    @admin = sign_in(name)
    @ada = sign_in("ada")
    @bot = create_bot("Reader#{SecureRandom.hex(3)}")
    @key = key(@bot)
    @room = create_room
    @clients = []
  end

  def teardown = @clients.each(&:close)

  def test_index_answers_what_rails_answers
    first = say(@room, "<p>first</p>", as: @ada)
    posted = message_id(bot_request(:Post, "/messages", "Hello from <b>a bot</b>"))
    res = bot_request(:Get, "/messages")
    assert_equal ["200", "application/json"], [res.code, res["content-type"].split(";").first]
    assert_equal "2", res["x-total-count"]
    assert_nil res["link"]
    list = JSON.parse(res.body)
    assert_equal [first, posted], list.map { |item| item["id"] }
    item = list.last
    created = Server.db.execute("SELECT created_at FROM messages WHERE id = ?", [posted]).flatten.first
    assert_equal "#{created[0, 10]}T#{created[11, 12]}Z", item["created_at"]
    assert_equal "Hello from a bot", item["body"]["plain_text"]
    assert_includes item["body"]["html"], "<b>a bot</b>"
    assert_equal({"id" => @bot, "role" => "bot"}, item["creator"].slice("id", "role"))
    assert_match %r{\Ahttp://127\.0\.0\.1:\d+/users/[^/]+/avatar\?v=\d+\z}, item["creator"]["avatar_url"]
    assert_equal({"id" => @room}, item["room"])
    assert_equal "http://127.0.0.1:#{Server.port}/rooms/#{@room}/messages/#{posted}", item["url"]
    assert_equal "member", JSON.parse(res.body).first["creator"]["role"]
  end

  def test_index_pages_with_link_before_and_after
    ids = Array.new(42) { |i| insert_message(@room, "<p>filler #{i}</p>", "2026-02-01 00:00:#{i.to_s.rjust(2, "0")}.000000") }
    res = bot_request(:Get, "/messages")
    assert_equal "42", res["x-total-count"]
    assert_equal ids.last(40), JSON.parse(res.body).map { |item| item["id"] }
    older = res["link"][/<(.*)>; rel="next"/, 1]
    assert_equal "http://127.0.0.1:#{Server.port}/rooms/#{@room}/#{@key}/messages?before=#{ids[2]}", older
    res = bot_request(:Get, "/messages?before=#{ids[2]}")
    assert_equal ids.first(2), JSON.parse(res.body).map { |item| item["id"] }
    assert_nil res["link"]

    res = bot_request(:Get, "/messages?after=#{ids[0]}")
    assert_equal ids[1, 40], JSON.parse(res.body).map { |item| item["id"] }
    assert_equal "/rooms/#{@room}/#{@key}/messages?after=#{ids[40]}", URI(res["link"][/<(.*)>/, 1]).request_uri
    res = bot_request(:Get, "/messages?after=#{ids[40]}")
    assert_equal [ids[41]], JSON.parse(res.body).map { |item| item["id"] }
    assert_nil res["link"]

    assert_equal "404", bot_request(:Get, "/messages?before=999999").code
    assert_equal "404", bot_request(:Get, "/messages?after=#{say(LOBBY, "<p>elsewhere</p>", as: @ada)}").code
  end

  def test_an_empty_room
    res = bot_request(:Get, "/messages")
    assert_equal ["200", "[]", "0", nil], [res.code, res.body, res["x-total-count"], res["link"]]
  end

  def test_the_key_in_a_bearer_token
    token = {"authorization" => "Bearer #{@key}"}
    assert_equal "201", raw(:Post, "/rooms/#{@room}/bot/messages", "From a header", token).code
    res = raw(:Get, "/rooms/#{@room}/bot/messages", nil, token)
    assert_equal "200", res.code
    assert_equal ["From a header"], JSON.parse(res.body).map { |item| item["body"]["plain_text"] }
    # Another service's token leaves the key in the path to try.
    assert_equal "200", raw(:Get, "/rooms/#{@room}/#{@key}/messages", nil, "authorization" => "Bearer other-token").code
    assert_equal "401", raw(:Get, "/rooms/#{@room}/bot/messages").code
    assert_equal "401", raw(:Get, "/rooms/#{@room}/bot/messages", nil, "authorization" => "Bearer #{@bot}-wrong").code
  end

  def test_update_and_delete_a_bots_own_message_live
    tab = watch(@room)
    id = message_id(bot_request(:Post, "/messages", "Deploying..."))
    assert tab.wait { |frame| frame["message"].to_s.include?(%(id="message_#{id}")) }

    res = bot_request(:Patch, "/messages/#{id}", "Deployed <b>now</b> 🚀")
    assert_equal "200", res.code
    item = JSON.parse(res.body)
    assert_equal [id, "Deployed now 🚀"], [item["id"], item["body"]["plain_text"]]
    assert_equal "Deployed now 🚀", plain(id)
    assert tab.wait { |frame| frame["message"].to_s.include?(%(target="presentation_message_#{id}")) }, "no live update"
    assert_equal "200", bot_request(:Put, "/messages/#{id}", "Deployed again").code

    assert_equal "422", bot_request(:Patch, "/messages/#{id}", "   ").code
    assert_equal "422", bot_request(:Patch, "/messages/#{id}", "\xFF".b).code
    assert_equal "Deployed again", plain(id)

    res = bot_request(:Delete, "/messages/#{id}")
    assert_equal ["204", ""], [res.code, res.body.to_s]
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM messages WHERE id = ?", [id]).flatten
    assert tab.wait { |frame| frame["message"].to_s.include?(%(action="remove" target="message_#{id}")) }, "no live removal"
    assert_equal "404", bot_request(:Delete, "/messages/#{id}").code
  end

  def test_an_edit_calls_no_webhook
    hook = TCPServer.new("127.0.0.1", 0)
    hooked = create_bot("Hooked#{SecureRandom.hex(3)}", "http://127.0.0.1:#{hook.addr[1]}/")
    Server.insert(:memberships, room_id: @room, user_id: hooked)
    id = message_id(bot_request(:Post, "/messages", "plain"))
    assert_equal "200", bot_request(:Patch, "/messages/#{id}", %(<p>now #{mention(hooked)}</p>)).code
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM spin_jobs WHERE payload LIKE ?", ["#{id}:%"]).flatten
  ensure
    hook&.close
  end

  def test_a_bot_changes_only_its_own_messages_in_its_rooms
    ada = say(@room, "<p>mine</p>", as: @ada)
    other = create_bot("Other#{SecureRandom.hex(3)}")
    Server.insert(:memberships, room_id: @room, user_id: other)
    theirs = message_id(raw(:Post, "/rooms/#{@room}/#{key(other)}/messages", "theirs"))
    [ada, theirs].each do |id|
      assert_equal "403", bot_request(:Patch, "/messages/#{id}", "Hijacked").code
      assert_equal "403", bot_request(:Delete, "/messages/#{id}").code
    end
    assert_equal ["mine", "theirs"], [plain(ada), plain(theirs)]

    elsewhere = say(PRIVATE, "<p>private</p>", as: @ada)
    assert_equal "404", raw(:Patch, "/rooms/#{PRIVATE}/#{@key}/messages/#{elsewhere}", "x").code
    assert_equal "404", raw(:Get, "/rooms/#{PRIVATE}/#{@key}/messages").code
    # A message of another room, through a room the bot is in.
    assert_equal "404", bot_request(:Patch, "/messages/#{elsewhere}", "x").code
    assert_equal "private", plain(elsewhere)

    own = message_id(bot_request(:Post, "/messages", "before leaving"))
    Server.db.execute("DELETE FROM memberships WHERE room_id = ? AND user_id = ?", [@room, @bot])
    assert_equal "404", bot_request(:Get, "/messages").code
    assert_equal "404", bot_request(:Patch, "/messages/#{own}", "after").code
    assert_equal "404", bot_request(:Delete, "/messages/#{own}").code
    assert_equal "before leaving", plain(own)
  end

  def test_a_wrong_key_opens_nothing
    id = message_id(bot_request(:Post, "/messages", "kept"))
    eve = Server.db.execute("SELECT id FROM users WHERE email_address = 'eve@example.test'").flatten.first
    ["#{@bot}-wrong", "#{eve}-", "#{eve}-abc", "1-notakey"].each do |wrong|
      base = "/rooms/#{@room}/#{wrong}/messages"
      [[:Get, base], [:Patch, "#{base}/#{id}"], [:Delete, "#{base}/#{id}"], [:Post, "#{base}/#{id}/boosts"]].each do |method, path|
        assert_equal "401", raw(method, path, "x").code, "#{method} #{path}"
        assert_equal "401", raw(method, path, "x", "cookie" => @ada).code, "#{method} #{path} with a person's cookie"
      end
    end
    assert_equal "kept", plain(id)
    removed = create_bot("Gone#{SecureRandom.hex(3)}")
    gone = key(removed)
    Server.insert(:memberships, room_id: @room, user_id: removed)
    assert_equal "303", delete("/account/bots/#{removed}", as: @admin).code
    assert_equal "401", raw(:Get, "/rooms/#{@room}/#{gone}/messages").code
  end

  def test_boosts
    tab = watch(@room)
    id = say(@room, "<p>ship it</p>", as: @ada)
    res = bot_request(:Post, "/messages/#{id}/boosts", " 👀 ")
    assert_equal "201", res.code
    boost = JSON.parse(res.body)
    row = Server.db.execute("SELECT id, booster_id, content, created_at FROM boosts WHERE message_id = ?", [id]).first
    assert_equal [boost["id"], @bot, "👀"], row.first(3)
    assert_equal "#{row[3][0, 10]}T#{row[3][11, 12]}Z", boost["created_at"]
    assert_equal({"id" => @bot, "role" => "bot"}, boost["booster"].slice("id", "role"))
    assert_equal({"id" => id, "url" => "http://127.0.0.1:#{Server.port}/rooms/#{@room}/messages/#{id}"}, boost["message"])
    assert tab.wait { |frame| frame["message"].to_s.include?(%(target="boosts_message_#{id}")) }, "no live boost"

    assert_equal "422", bot_request(:Post, "/messages/#{id}/boosts", "   ").code
    assert_equal "422", bot_request(:Post, "/messages/#{id}/boosts", "x" * 17).code
    assert_equal "422", bot_request(:Post, "/messages/#{id}/boosts", "\xFF".b).code
    elsewhere = say(PRIVATE, "<p>private</p>", as: @ada)
    assert_equal "404", bot_request(:Post, "/messages/#{elsewhere}/boosts", "👀").code
    assert_equal "404", raw(:Post, "/rooms/#{PRIVATE}/#{@key}/messages/#{elsewhere}/boosts", "👀").code

    post("/messages/#{id}/boosts", {"boost[content]" => "👍"}, as: @ada)
    adas = Server.db.execute("SELECT id FROM boosts WHERE message_id = ? AND booster_id = 1", [id]).flatten.first
    assert_equal "404", bot_request(:Delete, "/messages/#{id}/boosts/#{adas}").code
    assert_equal "404", bot_request(:Delete, "/messages/#{say(@room, "<p>other</p>", as: @ada)}/boosts/#{boost["id"]}").code
    res = bot_request(:Delete, "/messages/#{id}/boosts/#{boost["id"]}")
    assert_equal "204", res.code
    assert_equal [adas], Server.db.execute("SELECT id FROM boosts WHERE message_id = ?", [id]).flatten
    assert tab.wait { |frame| frame["message"].to_s.include?(%(action="remove" target="boost_#{boost["id"]}")) }, "no live removal"
  end

  private

  def create_bot(name, url = "")
    assert_equal "303", post("/account/bots", {"user[name]" => name, "user[webhook_url]" => url}, as: @admin).code
    Server.db.execute("SELECT id FROM users WHERE name = ? AND role = 2", [name]).flatten.first
  end

  def key(bot) = "#{bot}-#{Server.db.execute("SELECT bot_token FROM users WHERE id = ?", [bot]).flatten.first}"

  # A closed room of its own with Ada and the bot, so counts start at zero.
  def create_room
    id = Server.insert(:rooms, name: "Api #{SecureRandom.hex(3)}", type: "Rooms::Closed", creator_id: 1)
    [1, @bot].each { |user| Server.insert(:memberships, room_id: id, user_id: user) }
    id
  end

  def insert_message(room, html, at)
    id = Server.insert(:messages, room_id: room, creator_id: 1, client_message_id: SecureRandom.uuid, created_at: at, updated_at: at)
    Server.insert(:action_text_rich_texts, name: "body", body: html, record_type: "Message", record_id: id, created_at: at, updated_at: at)
    Server.db.execute("INSERT INTO message_search_index (rowid, body) VALUES (?, ?)", [id, html.gsub(/<[^>]*>/, "")])
    id
  end

  def watch(room)
    tab = CableClient.new(Server.port, @ada).tap { |client| @clients << client }
    tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: get("/rooms/#{room}", as: @ada).body[/signed-stream-name="([^"]+)"/, 1])
    assert tab.wait_type("confirm_subscription")
    tab
  end

  def mention(id)
    sgid = [%({"_rails":{"data":"gid://campfire/User/#{id}?expires_in","pur":"attachable"}})].pack("m0")
    %(<action-text-attachment sgid="#{sgid}--0" content-type="application/vnd.campfire.mention"></action-text-attachment>)
  end

  def plain(id) = Server.db.execute("SELECT body FROM message_search_index WHERE rowid = ?", [id]).flatten.first

  def message_id(res)
    assert_equal "201", res.code, res.body
    res["location"][%r{/messages/(\d+)\z}, 1].to_i
  end

  # Under this test's room and key.
  def bot_request(method, path, text = nil) = raw(method, "/rooms/#{@room}/#{@key}#{path}", text)

  def raw(method, path, text = nil, headers = {})
    req = Net::HTTP.const_get(method).new(path)
    headers.each { |name, value| req[name] = value }
    unless text.nil?
      req["content-type"] = "text/plain"
      req.body = text
    end
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    refute_equal "500", res.code, "#{method} #{path}\n#{Server.log.lines.last(5).join}"
    res
  end
end
