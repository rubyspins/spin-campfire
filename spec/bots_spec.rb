require "securerandom"
require "spec_helper"

module BotsHelpers
  def create_bot(name, url = "")
    res = post("/account/bots", { "user[name]" => name, "user[webhook_url]" => url }, as: admin)
    expect([res.code, res["location"]]).to eq(["303", "/account/bots"])
    Server.db[:users].where(name:, role: 2).reverse_order(:id).get(:id)
  end

  def key(bot) = "#{bot}-#{Server.db[:users].where(id: bot).get(:bot_token)}"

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
      expect(post("/account/bots", { "user[name]" => "Sneaky" }, as: member).code).to eq("403")
      expect(patch("/account/bots/#{bot}", { "user[name]" => "Sneaky" }, as: member).code).to eq("403")
      expect(put("/account/bots/#{bot}/key", as: member).code).to eq("403")
      expect(delete("/account/bots/#{bot}", as: member).code).to eq("403")
    end

    it "creates a bot in every open room" do
      bot = create_bot("Deploys", "https://example.test/hook")
      expect(Server.db[:users].join(:webhooks, user_id: :id).where(users: { id: bot }).select_rows(users: %i[role status], webhooks: :url)).to eq([[2, 0, "https://example.test/hook"]])
      expect(members(LOBBY)).to include(bot)
      expect(members(PRIVATE)).not_to include(bot)
    end

    it "refuses a blank name and a webhook that isn't HTTP" do
      expect(post("/account/bots", { "user[name]" => " " }, as: admin).code).to eq("422")
      expect(post("/account/bots", { "user[name]" => "Hooked", "user[webhook_url]" => "ftp://example.test" }, as: admin).code).to eq("422")
    end

    it "changes a bot's name and webhook" do
      bot = create_bot("Deploys", "https://example.test/hook")
      hooks = Server.db[:webhooks].where(user_id: bot)
      expect(patch("/account/bots/#{bot}", { "user[name]" => "Releases", "user[webhook_url]" => "" }, as: admin).code).to eq("303")
      expect(Server.db[:users].where(id: bot).get(:name)).to eq("Releases")
      expect(hooks.count).to eq(0)
      expect(put("/account/bots/#{bot}", { "user[name]" => "Releases", "user[webhook_url]" => "https://example.test/new" }, as: admin).code).to eq("303")
      expect(hooks.select_map(:url)).to eq(["https://example.test/new"])
    end

    it "gives a new key, and the old one stops working" do
      bot = create_bot("Deploys")
      old = key(bot)
      res = put("/account/bots/#{bot}/key", as: admin)
      expect([res.code, res["location"]]).to eq(["303", "/account/bots/#{bot}/edit"])
      expect(key(bot)).not_to eq(old)
      expect(post_as_bot(LOBBY, old, "stale").code).to eq("401")
      expect(post_as_bot(LOBBY, key(bot), "fresh").code).to eq("201")
    end

    it "removes a bot from its rooms, with its key and webhook" do
      bot = create_bot("Deploys", "https://example.test/hook")
      current = key(bot)
      expect(delete("/account/bots/#{bot}", as: admin).code).to eq("303")
      expect(Server.db[:users].where(id: bot).get(:status)).to eq(1)
      expect(Server.db[:webhooks].where(user_id: bot).count).to eq(0)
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
      creator = Server.db[:messages].where(id:).get(:creator_id)
      expect(creator).to eq(bot)
      body = Server.db[:action_text_rich_texts].where(record_type: "Message", record_id: id).get(:body)
      expect(body).to include("<b>passed</b>")
      expect(get("/rooms/#{LOBBY}", as: member).body).to include("Poster")
    end

    it "refuses other rooms, bad text and wrong keys" do
      bot = create_bot("Poster")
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
        res = post(path, { "body" => "hi" })
        expect(%w[302 401 404 405]).to(include(res.code), path)
        expect(res.code).not_to eq("201")
      end
      expect(Server.db[:messages].where(creator_id: bot).count).to eq(0)
      expect(get("/rooms/#{LOBBY}")["location"]).to eq("/session/new")
      expect(get("/users/me/profile?bot_key=#{k}")["location"]).to eq("/session/new")
      expect(post("/rooms/#{LOBBY}/messages?bot_key=#{k}", { "message[body]" => "hi" }).code).to eq("401")
      expect(post("/rooms/#{LOBBY}/messages", { "message[body]" => "hi" }, authorization: "Bearer #{k}").code).to eq("401")
      expect(get("/account/bots", authorization: "Bearer #{k}")["location"]).to eq("/session/new")
    end

    it "refuses a person's cookie on the bot's route" do
      expect(post("/rooms/#{LOBBY}/1-notakey/messages", { "body" => "hi" }, as: member).code).to eq("401")
      eve = Server.db[:users].where(email_address: "eve@example.test").get(:id)
      expect(post("/rooms/#{LOBBY}/#{eve}-/messages", { "body" => "hi" }, as: member).code).to eq("401")
      expect(post("/rooms/#{LOBBY}/#{eve}-abc/messages", { "body" => "hi" }, as: member).code).to eq("401")
    end
  end
end
