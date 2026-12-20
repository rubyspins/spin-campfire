require "securerandom"
require "spec_helper"

module BotsHelpers
  def create_bot(name, url = "")
    res = post("/account/bots", {"user[name]" => name, "user[webhook_url]" => url}, as: admin)
    expect([res.code, res["location"]]).to eq(["303", "/account/bots"])
    Server.db.execute("SELECT id FROM users WHERE name = ? AND role = 2 ORDER BY id DESC LIMIT 1", [name]).flatten.first
  end

  def key(bot) = "#{bot}-#{Server.db.execute("SELECT bot_token FROM users WHERE id = ?", [bot]).flatten.first}"

  def post_as_bot(room, key, text, type = "text/plain")
    req = Net::HTTP::Post.new("/rooms/#{room}/#{key}/messages")
    req["content-type"] = type
    req.body = text
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    expect(res.code).not_to(eq("500"), Server.log.lines.last(5).join)
    res
  end
end

include BotsHelpers

describe "Bots" do
  let(:admin) do
    name = "botadmin#{SecureRandom.hex(4)}"
    person(name, role: 1)
    sign_in(name)
  end
  let(:member) { sign_in("eve") }

  context "managing" do
    it "is for administrators" do
      bot = create_bot("Pages bot")
      ["/account/bots", "/account/bots/new", "/account/bots/#{bot}/edit"].each do |path|
        expect(get(path, as: admin).code).to(eq("200"), path)
        expect(get(path, as: member).code).to(eq("403"), path)
      end
      expect(get("/account/bots", as: admin).body).to include("/rooms/#{LOBBY}/#{key(bot)}/messages")
      expect(get("/account/bots/1/edit", as: admin).code).to eq("404")
      expect(post("/account/bots", {"user[name]" => "Sneaky"}, as: member).code).to eq("403")
      expect(patch("/account/bots/#{bot}", {"user[name]" => "Sneaky"}, as: member).code).to eq("403")
      expect(put("/account/bots/#{bot}/key", as: member).code).to eq("403")
      expect(delete("/account/bots/#{bot}", as: member).code).to eq("403")
    end

    it "creates, edits, gives a new key to and removes a bot" do
      expect(post("/account/bots", {"user[name]" => " "}, as: admin).code).to eq("422")
      expect(post("/account/bots", {"user[name]" => "Hooked", "user[webhook_url]" => "ftp://example.test"}, as: admin).code).to eq("422")
      bot = create_bot("Deploys", "https://example.test/hook")
      expect(Server.db.execute("SELECT u.role, u.status, w.url FROM users u JOIN webhooks w ON w.user_id = u.id WHERE u.id = ?", [bot])).to eq([[2, 0, "https://example.test/hook"]])
      expect(members(LOBBY)).to include(bot)
      expect(members(PRIVATE)).not_to include(bot)

      expect(patch("/account/bots/#{bot}", {"user[name]" => "Releases", "user[webhook_url]" => ""}, as: admin).code).to eq("303")
      expect(Server.db.execute("SELECT name FROM users WHERE id = ?", [bot]).flatten).to eq(["Releases"])
      expect(Server.db.execute("SELECT COUNT(*) FROM webhooks WHERE user_id = ?", [bot]).flatten).to eq([0])
      expect(put("/account/bots/#{bot}", {"user[name]" => "Releases", "user[webhook_url]" => "https://example.test/new"}, as: admin).code).to eq("303")
      expect(Server.db.execute("SELECT url FROM webhooks WHERE user_id = ?", [bot]).flatten).to eq(["https://example.test/new"])

      old = key(bot)
      res = put("/account/bots/#{bot}/key", as: admin)
      expect([res.code, res["location"]]).to eq(["303", "/account/bots/#{bot}/edit"])
      expect(key(bot)).not_to eq(old)
      expect(post_as_bot(LOBBY, old, "stale").code).to eq("401")
      expect(post_as_bot(LOBBY, key(bot), "fresh").code).to eq("201")

      current = key(bot)
      expect(delete("/account/bots/#{bot}", as: admin).code).to eq("303")
      expect(Server.db.execute("SELECT status FROM users WHERE id = ?", [bot]).flatten).to eq([1])
      expect(Server.db.execute("SELECT COUNT(*) FROM webhooks WHERE user_id = ?", [bot]).flatten).to eq([0])
      expect(members(LOBBY)).not_to include(bot)
      expect(get("/account/bots/#{bot}/edit", as: admin).code).to eq("404")
      expect(post_as_bot(LOBBY, current, "gone").code).to eq("401")
    end
  end

  context "posting" do
    it "posts text" do
      bot = create_bot("Poster")
      res = post_as_bot(LOBBY, key(bot), "Build <b>passed</b> &amp; shipped")
      expect(res.code).to eq("201")
      id = res["location"][%r{/rooms/#{LOBBY}/messages/(\d+)\z}o, 1].to_i
      creator, = Server.db.execute("SELECT creator_id FROM messages WHERE id = ?", [id]).first
      expect(creator).to eq(bot)
      body = Server.db.execute("SELECT body FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = ?", [id]).flatten.first
      expect(body).to include("<b>passed</b>")
      expect(get("/rooms/#{LOBBY}", as: member).body).to include("Poster")

      expect(post_as_bot(PRIVATE, key(bot), "not a member").code).to eq("404")
      expect(post_as_bot(LOBBY, key(bot), "  ").code).to eq("422")
      expect(post_as_bot(LOBBY, key(bot), "\xFF".b).code).to eq("400")
      expect(post_as_bot(LOBBY, key(bot), "--x\r\n", "multipart/form-data; boundary=x").code).to eq("415")
      ["#{bot}-wrong", bot.to_s, "x-#{key(bot).split("-").last}", "#{bot + 1000}-#{key(bot).split("-").last}"].each do |wrong|
        expect(post_as_bot(LOBBY, wrong, "hi").code).to(eq("401"), wrong)
      end
    end

    it "accepts a key only on the bot's route" do
      bot = create_bot("Narrow")
      k = key(bot)
      ["/rooms/#{LOBBY}/#{k}", "/rooms/#{LOBBY}/#{k}/messages/1", "/rooms/#{LOBBY}/#{k}/messages/x", "/#{k}/rooms/#{LOBBY}/messages"].each do |path|
        res = post(path, {"body" => "hi"})
        expect(%w[302 401 404 405]).to(include(res.code), path)
        expect(res.code).not_to eq("201")
      end
      expect(Server.db.execute("SELECT COUNT(*) FROM messages WHERE creator_id = ?", [bot]).flatten).to eq([0])
      expect(get("/rooms/#{LOBBY}")["location"]).to eq("/session/new")
      expect(get("/users/me/profile?bot_key=#{k}")["location"]).to eq("/session/new")
      expect(post("/rooms/#{LOBBY}/messages?bot_key=#{k}", {"message[body]" => "hi"}).code).to eq("401")
      expect(post("/rooms/#{LOBBY}/messages", {"message[body]" => "hi"}, authorization: "Bearer #{k}").code).to eq("401")
      expect(get("/account/bots", authorization: "Bearer #{k}")["location"]).to eq("/session/new")
    end

    it "refuses a person's cookie on the bot's route" do
      expect(post("/rooms/#{LOBBY}/1-notakey/messages", {"body" => "hi"}, as: member).code).to eq("401")
      eve = Server.db.execute("SELECT id FROM users WHERE email_address = 'eve@example.test'").flatten.first
      expect(post("/rooms/#{LOBBY}/#{eve}-/messages", {"body" => "hi"}, as: member).code).to eq("401")
      expect(post("/rooms/#{LOBBY}/#{eve}-abc/messages", {"body" => "hi"}, as: member).code).to eq("401")
    end
  end
end
