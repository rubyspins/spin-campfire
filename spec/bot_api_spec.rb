require "json"
require "securerandom"
require "spec_helper"

# The bot API beside posting: reading, editing and deleting messages, and boosts.
module BotApiHelpers
  def create_bot(name, url = "")
    expect(post("/account/bots", { "user[name]" => name, "user[webhook_url]" => url }, as: admin).code).to eq("303")
    Server.db[:users].where(name:, role: 2).get(:id)
  end

  def key(bot) = "#{bot}-#{Server.db[:users].where(id: bot).get(:bot_token)}"

  # A closed room of its own with Ada and the bot, so counts start at zero.
  def create_room
    id = Server.insert(:rooms, name: "Api #{SecureRandom.hex(3)}", type: "Rooms::Closed", creator_id: 1)
    [1, bot].each { |user| Server.insert(:memberships, room_id: id, user_id: user) }
    id
  end

  def insert_message(room, text, at)
    id = Server.insert(:messages, room_id: room, creator_id: 1, client_message_id: SecureRandom.uuid, created_at: at, updated_at: at)
    Server.insert(:action_text_rich_texts, name: "body", body: "<p>#{text}</p>", record_type: "Message", record_id: id, created_at: at, updated_at: at)
    Server.db[:message_search_index].insert(rowid: id, body: text)
    id
  end

  def watch(room)
    tab = CableClient.new(Server.port, ada).tap { |client| clients << client }
    tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: get("/rooms/#{room}", as: ada).body[/signed-stream-name="([^"]+)"/, 1])
    expect(tab.wait_type("confirm_subscription")).to be_truthy
    tab
  end

  def mention(id)
    sgid = [%({"_rails":{"data":"gid://campfire/User/#{id}?expires_in","pur":"attachable"}})].pack("m0")
    %(<action-text-attachment sgid="#{sgid}--0" content-type="application/vnd.campfire.mention"></action-text-attachment>)
  end

  def plain(id) = Server.db[:message_search_index].where(rowid: id).get(:body)

  def message_id(res)
    expect(res.code).to(eq("201"), res.body)
    res["location"][%r{/messages/(\d+)\z}, 1].to_i
  end

  # Under this test's room and key.
  def bot_request(method, path, text = nil) = raw(method, "/rooms/#{room}/#{bot_key}#{path}", text)

  def raw(method, path, text = nil, headers = {})
    req = Net::HTTP.const_get(method).new(path)
    headers.each { |name, value| req[name] = value }
    unless text.nil?
      req["content-type"] = "text/plain"
      req.body = text
    end
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    expect(res.code).not_to(eq("500"), "#{method} #{path}\n#{Server.log.lines.last(5).join}")
    res
  end
end

include BotApiHelpers

describe "Bot API" do
  let(:admin) do
    name = "apiadmin#{SecureRandom.hex(4)}"
    person(name, role: 1)
    sign_in(name)
  end
  let(:ada) { sign_in("ada") }
  let(:bot) { create_bot("Reader#{SecureRandom.hex(3)}") }
  let(:bot_key) { key(bot) }
  let(:room) { create_room }
  let(:clients) { [] }
  after { clients.each(&:close) }

  context "listing messages" do
    it "answers what Rails answers" do
      first = say(room, "<p>first</p>", as: ada)
      posted = message_id(bot_request(:Post, "/messages", "Hello from <b>a bot</b>"))
      res = bot_request(:Get, "/messages")
      expect([res.code, res["content-type"].split(";").first]).to eq(["200", "application/json"])
      expect(res["x-total-count"]).to eq("2")
      expect(res["link"]).to be_nil
      list = JSON.parse(res.body)
      expect(list.map { |item| item["id"] }).to eq([first, posted])
      item = list.last
      created = Server.db[:messages].where(id: posted).get(:created_at)
      expect(item["created_at"]).to eq("#{created[0, 10]}T#{created[11, 12]}Z")
      expect(item["body"]["plain_text"]).to eq("Hello from a bot")
      expect(item["body"]["html"]).to include("<b>a bot</b>")
      expect(item["creator"].slice("id", "role")).to eq({ "id" => bot, "role" => "bot" })
      expect(item["creator"]["avatar_url"]).to match(%r{\Ahttp://127\.0\.0\.1:\d+/users/[^/]+/avatar\?v=\d+\z})
      expect(item["room"]).to eq({ "id" => room })
      expect(item["url"]).to eq("http://127.0.0.1:#{Server.port}/rooms/#{room}/messages/#{posted}")
      expect(JSON.parse(res.body).first["creator"]["role"]).to eq("member")
    end

    it "links to the pages before and after" do
      ids = Array.new(42) { |i| insert_message(room, "filler #{i}", "2026-02-01 00:00:#{i.to_s.rjust(2, "0")}.000000") }
      res = bot_request(:Get, "/messages")
      expect(res["x-total-count"]).to eq("42")
      expect(JSON.parse(res.body).map { |item| item["id"] }).to eq(ids.last(40))
      older = res["link"][/<(.*)>; rel="next"/, 1]
      expect(older).to eq("http://127.0.0.1:#{Server.port}/rooms/#{room}/#{bot_key}/messages?before=#{ids[2]}")
      res = bot_request(:Get, "/messages?before=#{ids[2]}")
      expect(JSON.parse(res.body).map { |item| item["id"] }).to eq(ids.first(2))
      expect(res["link"]).to be_nil

      res = bot_request(:Get, "/messages?after=#{ids[0]}")
      expect(JSON.parse(res.body).map { |item| item["id"] }).to eq(ids[1, 40])
      expect(URI(res["link"][/<(.*)>/, 1]).request_uri).to eq("/rooms/#{room}/#{bot_key}/messages?after=#{ids[40]}")
      res = bot_request(:Get, "/messages?after=#{ids[40]}")
      expect(JSON.parse(res.body).map { |item| item["id"] }).to eq([ids[41]])
      expect(res["link"]).to be_nil

      expect(bot_request(:Get, "/messages?before=999999").code).to eq("404")
      expect(bot_request(:Get, "/messages?after=#{say(LOBBY, "<p>elsewhere</p>", as: ada)}").code).to eq("404")
    end

    it "answers an empty room with an empty list" do
      res = bot_request(:Get, "/messages")
      expect([res.code, res.body, res["x-total-count"], res["link"]]).to eq(["200", "[]", "0", nil])
    end
  end

  context "keys" do
    it "also works as a bearer token" do
      token = { "authorization" => "Bearer #{bot_key}" }
      expect(raw(:Post, "/rooms/#{room}/bot/messages", "From a header", token).code).to eq("201")
      res = raw(:Get, "/rooms/#{room}/bot/messages", nil, token)
      expect(res.code).to eq("200")
      expect(JSON.parse(res.body).map { |item| item["body"]["plain_text"] }).to eq(["From a header"])
      # Another service's token leaves the key in the path to try.
      expect(raw(:Get, "/rooms/#{room}/#{bot_key}/messages", nil, "authorization" => "Bearer other-token").code).to eq("200")
      expect(raw(:Get, "/rooms/#{room}/bot/messages").code).to eq("401")
      expect(raw(:Get, "/rooms/#{room}/bot/messages", nil, "authorization" => "Bearer #{bot}-wrong").code).to eq("401")
    end

    it "opens nothing with a wrong key" do
      id = message_id(bot_request(:Post, "/messages", "kept"))
      eve = Server.db[:users].where(email_address: "eve@example.test").get(:id)
      ["#{bot}-wrong", "#{eve}-", "#{eve}-abc", "1-notakey"].each do |wrong|
        base = "/rooms/#{room}/#{wrong}/messages"
        [[:Get, base], [:Patch, "#{base}/#{id}"], [:Delete, "#{base}/#{id}"], [:Post, "#{base}/#{id}/boosts"]].each do |method, path|
          expect(raw(method, path, "x").code).to(eq("401"), "#{method} #{path}")
          expect(raw(method, path, "x", "cookie" => ada).code).to(eq("401"), "#{method} #{path} with a person's cookie")
        end
      end
      expect(plain(id)).to eq("kept")
      removed = create_bot("Gone#{SecureRandom.hex(3)}")
      gone = key(removed)
      Server.insert(:memberships, room_id: room, user_id: removed)
      expect(delete("/account/bots/#{removed}", as: admin).code).to eq("303")
      expect(raw(:Get, "/rooms/#{room}/#{gone}/messages").code).to eq("401")
    end
  end

  context "changing messages" do
    it "updates and deletes a bot's own message on open pages" do
      tab = watch(room)
      id = message_id(bot_request(:Post, "/messages", "Deploying..."))
      expect(tab.wait { |frame| frame["message"].to_s.include?(%(id="message_#{id}")) }).to be_truthy

      res = bot_request(:Patch, "/messages/#{id}", "Deployed <b>now</b> 🚀")
      expect(res.code).to eq("200")
      item = JSON.parse(res.body)
      expect([item["id"], item["body"]["plain_text"]]).to eq([id, "Deployed now 🚀"])
      expect(plain(id)).to eq("Deployed now 🚀")
      expect(tab.wait { |frame| frame["message"].to_s.include?(%(target="presentation_message_#{id}")) }).to(be_truthy, "no live update")
      expect(bot_request(:Put, "/messages/#{id}", "Deployed again").code).to eq("200")

      expect(bot_request(:Patch, "/messages/#{id}", "   ").code).to eq("422")
      expect(bot_request(:Patch, "/messages/#{id}", "\xFF".b).code).to eq("400")
      expect(plain(id)).to eq("Deployed again")

      res = bot_request(:Delete, "/messages/#{id}")
      expect([res.code, res.body.to_s]).to eq(["204", ""])
      expect(Server.db[:messages].where(id:).count).to eq(0)
      expect(tab.wait { |frame| frame["message"].to_s.include?(%(action="remove" target="message_#{id}")) }).to(be_truthy, "no live removal")
      expect(bot_request(:Delete, "/messages/#{id}").code).to eq("404")
    end

    it "calls no webhook for an edit" do
      hook = TCPServer.new("127.0.0.1", 0)
      hooked = create_bot("Hooked#{SecureRandom.hex(3)}", "http://127.0.0.1:#{hook.addr[1]}/")
      Server.insert(:memberships, room_id: room, user_id: hooked)
      id = message_id(bot_request(:Post, "/messages", "plain"))
      expect(bot_request(:Patch, "/messages/#{id}", %(<p>now #{mention(hooked)}</p>)).code).to eq("200")
      expect(Server.db[:spin_jobs].where("payload LIKE ?", "#{id}:%").count).to eq(0)
    ensure
      hook&.close
    end

    it "leaves other people's messages alone" do
      mine = say(room, "<p>mine</p>", as: ada)
      other = create_bot("Other#{SecureRandom.hex(3)}")
      Server.insert(:memberships, room_id: room, user_id: other)
      theirs = message_id(raw(:Post, "/rooms/#{room}/#{key(other)}/messages", "theirs"))
      [mine, theirs].each do |id|
        expect(bot_request(:Patch, "/messages/#{id}", "Hijacked").code).to eq("403")
        expect(bot_request(:Delete, "/messages/#{id}").code).to eq("403")
      end
      expect([plain(mine), plain(theirs)]).to eq(%w[mine theirs])
    end

    it "reaches no message of a room the bot isn't in" do
      elsewhere = say(PRIVATE, "<p>private</p>", as: ada)
      expect(raw(:Patch, "/rooms/#{PRIVATE}/#{bot_key}/messages/#{elsewhere}", "x").code).to eq("404")
      expect(raw(:Get, "/rooms/#{PRIVATE}/#{bot_key}/messages").code).to eq("404")
      # A message of another room, through a room the bot is in.
      expect(bot_request(:Patch, "/messages/#{elsewhere}", "x").code).to eq("404")
      expect(plain(elsewhere)).to eq("private")
    end

    it "stops when the bot leaves the room" do
      own = message_id(bot_request(:Post, "/messages", "before leaving"))
      Server.db[:memberships].where(room_id: room, user_id: bot).delete
      expect(bot_request(:Get, "/messages").code).to eq("404")
      expect(bot_request(:Patch, "/messages/#{own}", "after").code).to eq("404")
      expect(bot_request(:Delete, "/messages/#{own}").code).to eq("404")
      expect(plain(own)).to eq("before leaving")
    end
  end

  it "boosts a message on open pages" do
    tab = watch(room)
    id = say(room, "<p>ship it</p>", as: ada)
    res = bot_request(:Post, "/messages/#{id}/boosts", " 👀 ")
    expect(res.code).to eq("201")
    boost = JSON.parse(res.body)
    row = Server.db[:boosts].where(message_id: id).select_rows(:id, :booster_id, :content, :created_at).first
    expect(row.first(3)).to eq([boost["id"], bot, "👀"])
    expect(boost["created_at"]).to eq("#{row[3][0, 10]}T#{row[3][11, 12]}Z")
    expect(boost["booster"].slice("id", "role")).to eq({ "id" => bot, "role" => "bot" })
    expect(boost["message"]).to eq({ "id" => id, "url" => "http://127.0.0.1:#{Server.port}/rooms/#{room}/messages/#{id}" })
    expect(tab.wait { |frame| frame["message"].to_s.include?(%(target="boosts_message_#{id}")) }).to(be_truthy, "no live boost")
  end

  it "refuses bad boosts, and those for messages it can't see" do
    id = say(room, "<p>ship it</p>", as: ada)
    expect(bot_request(:Post, "/messages/#{id}/boosts", "   ").code).to eq("422")
    expect(bot_request(:Post, "/messages/#{id}/boosts", "x" * 17).code).to eq("422")
    expect(bot_request(:Post, "/messages/#{id}/boosts", "\xFF".b).code).to eq("400")
    elsewhere = say(PRIVATE, "<p>private</p>", as: ada)
    expect(bot_request(:Post, "/messages/#{elsewhere}/boosts", "👀").code).to eq("404")
    expect(raw(:Post, "/rooms/#{PRIVATE}/#{bot_key}/messages/#{elsewhere}/boosts", "👀").code).to eq("404")
  end

  it "takes back only its own boosts" do
    tab = watch(room)
    id = say(room, "<p>ship it</p>", as: ada)
    boost = JSON.parse(bot_request(:Post, "/messages/#{id}/boosts", "👀").body)
    post("/messages/#{id}/boosts", { "boost[content]" => "👍" }, as: ada)
    adas = Server.db[:boosts].where(message_id: id, booster_id: 1).get(:id)
    expect(bot_request(:Delete, "/messages/#{id}/boosts/#{adas}").code).to eq("404")
    expect(bot_request(:Delete, "/messages/#{say(room, "<p>other</p>", as: ada)}/boosts/#{boost["id"]}").code).to eq("404")
    res = bot_request(:Delete, "/messages/#{id}/boosts/#{boost["id"]}")
    expect(res.code).to eq("204")
    expect(Server.db[:boosts].where(message_id: id).select_map(:id)).to eq([adas])
    expect(tab.wait { |frame| frame["message"].to_s.include?(%(action="remove" target="boost_#{boost["id"]}")) }).to(be_truthy, "no live removal")
  end
end
