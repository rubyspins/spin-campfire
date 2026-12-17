# frozen_string_literal: true

require "securerandom"
require "test_helper"

class BotsTest < CampfireTest
  def setup
    name = "botadmin#{SecureRandom.hex(4)}"
    person(name, role: 1)
    @admin = sign_in(name)
    @member = sign_in("eve")
  end

  def test_bot_pages_for_an_administrator_and_a_member
    bot = create_bot("Pages bot")
    ["/account/bots", "/account/bots/new", "/account/bots/#{bot}/edit"].each do |path|
      assert_equal "200", get(path, as: @admin).code, path
      assert_equal "403", get(path, as: @member).code, path
    end
    assert_includes get("/account/bots", as: @admin).body, "/rooms/#{LOBBY}/#{key(bot)}/messages"
    assert_equal "404", get("/account/bots/1/edit", as: @admin).code
    assert_equal "403", post("/account/bots", {"user[name]" => "Sneaky"}, as: @member).code
    assert_equal "403", patch("/account/bots/#{bot}", {"user[name]" => "Sneaky"}, as: @member).code
    assert_equal "403", put("/account/bots/#{bot}/key", as: @member).code
    assert_equal "403", delete("/account/bots/#{bot}", as: @member).code
  end

  def test_create_edit_new_key_and_remove
    assert_equal "422", post("/account/bots", {"user[name]" => " "}, as: @admin).code
    assert_equal "422", post("/account/bots", {"user[name]" => "Hooked", "user[webhook_url]" => "ftp://example.test"}, as: @admin).code
    bot = create_bot("Deploys", "https://example.test/hook")
    assert_equal [[2, 0, "https://example.test/hook"]], Server.db.execute("SELECT u.role, u.status, w.url FROM users u JOIN webhooks w ON w.user_id = u.id WHERE u.id = ?", [bot])
    assert_includes members(LOBBY), bot
    refute_includes members(PRIVATE), bot

    assert_equal "303", patch("/account/bots/#{bot}", {"user[name]" => "Releases", "user[webhook_url]" => ""}, as: @admin).code
    assert_equal ["Releases"], Server.db.execute("SELECT name FROM users WHERE id = ?", [bot]).flatten
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM webhooks WHERE user_id = ?", [bot]).flatten
    assert_equal "303", put("/account/bots/#{bot}", {"user[name]" => "Releases", "user[webhook_url]" => "https://example.test/new"}, as: @admin).code
    assert_equal ["https://example.test/new"], Server.db.execute("SELECT url FROM webhooks WHERE user_id = ?", [bot]).flatten

    old = key(bot)
    res = put("/account/bots/#{bot}/key", as: @admin)
    assert_equal ["303", "/account/bots/#{bot}/edit"], [res.code, res["location"]]
    refute_equal old, key(bot)
    assert_equal "401", post_as_bot(LOBBY, old, "stale").code
    assert_equal "201", post_as_bot(LOBBY, key(bot), "fresh").code

    current = key(bot)
    assert_equal "303", delete("/account/bots/#{bot}", as: @admin).code
    assert_equal [1], Server.db.execute("SELECT status FROM users WHERE id = ?", [bot]).flatten
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM webhooks WHERE user_id = ?", [bot]).flatten
    refute_includes members(LOBBY), bot
    assert_equal "404", get("/account/bots/#{bot}/edit", as: @admin).code
    assert_equal "401", post_as_bot(LOBBY, current, "gone").code
  end

  def test_a_bot_posts_text
    bot = create_bot("Poster")
    res = post_as_bot(LOBBY, key(bot), "Build <b>passed</b> &amp; shipped")
    assert_equal "201", res.code
    id = res["location"][%r{/rooms/#{LOBBY}/messages/(\d+)\z}, 1].to_i
    creator, = Server.db.execute("SELECT creator_id FROM messages WHERE id = ?", [id]).first
    assert_equal bot, creator
    body = Server.db.execute("SELECT body FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = ?", [id]).flatten.first
    assert_includes body, "<b>passed</b>"
    assert_includes get("/rooms/#{LOBBY}", as: @member).body, "Poster"

    assert_equal "404", post_as_bot(PRIVATE, key(bot), "not a member").code
    assert_equal "422", post_as_bot(LOBBY, key(bot), "  ").code
    assert_equal "422", post_as_bot(LOBBY, key(bot), "\xFF".b).code
    assert_equal "415", post_as_bot(LOBBY, key(bot), "--x\r\n", "multipart/form-data; boundary=x").code
    ["#{bot}-wrong", "#{bot}", "x-#{key(bot).split("-").last}", "#{bot + 1000}-#{key(bot).split("-").last}"].each do |wrong|
      assert_equal "401", post_as_bot(LOBBY, wrong, "hi").code, wrong
    end
  end

  def test_a_bot_key_works_only_on_its_route
    bot = create_bot("Narrow")
    k = key(bot)
    ["/rooms/#{LOBBY}/#{k}", "/rooms/#{LOBBY}/#{k}/messages/1", "/rooms/#{LOBBY}/#{k}/messages/x", "/#{k}/rooms/#{LOBBY}/messages"].each do |path|
      res = post(path, {"body" => "hi"})
      assert_includes ["302", "401", "404"], res.code, path
      refute_equal "201", res.code
    end
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM messages WHERE creator_id = ?", [bot]).flatten
    assert_equal "/session/new", get("/rooms/#{LOBBY}/#{k}/messages")["location"]
    assert_equal "/session/new", get("/rooms/#{LOBBY}")["location"]
    assert_equal "/session/new", get("/users/me/profile?bot_key=#{k}")["location"]
    assert_equal "401", post("/rooms/#{LOBBY}/messages?bot_key=#{k}", {"message[body]" => "hi"}).code
    assert_equal "401", post("/rooms/#{LOBBY}/messages", {"message[body]" => "hi"}, authorization: "Bearer #{k}").code
    assert_equal "/session/new", get("/account/bots", authorization: "Bearer #{k}")["location"]
  end

  def test_a_persons_cookie_does_not_work_on_the_bot_route
    assert_equal "401", post("/rooms/#{LOBBY}/1-notakey/messages", {"body" => "hi"}, as: @member).code
    eve = Server.db.execute("SELECT id FROM users WHERE email_address = 'eve@example.test'").flatten.first
    assert_equal "401", post("/rooms/#{LOBBY}/#{eve}-/messages", {"body" => "hi"}, as: @member).code
    assert_equal "401", post("/rooms/#{LOBBY}/#{eve}-abc/messages", {"body" => "hi"}, as: @member).code
  end

  private

  def create_bot(name, url = "")
    res = post("/account/bots", {"user[name]" => name, "user[webhook_url]" => url}, as: @admin)
    assert_equal ["303", "/account/bots"], [res.code, res["location"]]
    Server.db.execute("SELECT id FROM users WHERE name = ? AND role = 2 ORDER BY id DESC LIMIT 1", [name]).flatten.first
  end

  def key(bot) = "#{bot}-#{Server.db.execute("SELECT bot_token FROM users WHERE id = ?", [bot]).flatten.first}"

  def post_as_bot(room, key, text, type = "text/plain")
    req = Net::HTTP::Post.new("/rooms/#{room}/#{key}/messages")
    req["content-type"] = type
    req.body = text
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    refute_equal "500", res.code, Server.log.lines.last(5).join
    res
  end
end
