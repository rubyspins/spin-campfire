require "json"
require "securerandom"
require "socket"
require "zlib"
require "spec_helper"

# Chat bots' webhooks, against a bot server in this process.
module WebhooksHelpers
  # A webhook endpoint. The path picks the answer; every request is kept.
  class BotServer
    PNG = begin
      chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
      "\x89PNG\r\n\x1A\n".b + chunk.call("IHDR", [1, 1, 8, 2, 0, 0, 0].pack("NNC5")) +
        chunk.call("IDAT", Zlib::Deflate.deflate("\x00\xFF\x00\x00".b)) + chunk.call("IEND", "")
    end

    attr_reader :port

    def initialize
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @requests = Queue.new
      @thread = Thread.new { loop { Thread.new(@server.accept) { |client| serve(client) } } }
    end

    def url(path) = "http://127.0.0.1:#{@port}/#{path}"

    def close
      @thread.kill
      @server.close
    end

    # The next request, or nil after seconds.
    def request(seconds = 5) = @requests.pop(timeout: seconds)

    private

    def serve(client)
      line = client.gets.to_s
      headers = {}
      while (header = client.gets.to_s) != "\r\n" && !header.empty?
        name, value = header.split(":", 2)
        headers[name.downcase] = value.strip
      end
      body = client.read(headers["content-length"].to_i)
      path = line.split[1].to_s
      @requests << {path: path, type: headers["content-type"], body: body}
      case path
      when "/text" then answer(client, 200, "text/plain; charset=utf-8", "Deployed <b>it</b>")
      when "/html" then answer(client, 200, "text/html", "<p>Build <strong>passed</strong></p><script>x</script>")
      when "/image" then answer(client, 200, "image/png", PNG)
      when "/slow" then (sleep 8
                         answer(client, 200, "text/plain", "too late"))
      when "/large" then answer(client, 200, "text/plain", "x" * ((1024 * 1024) + 1))
      when "/error" then answer(client, 500, "text/plain", "broken")
      when "/ack" then answer(client, 200, "text/html", " \r\n")
      when "/redirect" then answer(client, 302, "text/plain", "", "location: #{url("text")}\r\n")
      else answer(client, 204, "text/plain", "")
      end
    rescue IOError, SystemCallError
      nil
    ensure
      client.close
    end

    def answer(client, status, type, body, extra = "")
      client.write("HTTP/1.1 #{status} X\r\ncontent-type: #{type}\r\ncontent-length: #{body.bytesize}\r\n#{extra}connection: close\r\n\r\n")
      client.write(body)
    end
  end

  # A bot in the lobby with a webhook at path, and its name.
  def create_bot(path)
    name = "Bot#{SecureRandom.hex(3)}"
    res = post("/account/bots", {"user[name]" => name, "user[webhook_url]" => @bots.url(path)}, as: @admin)
    expect(res.code).to eq("303")
    [Server.db.execute("SELECT id FROM users WHERE name = ? AND role = 2", [name]).flatten.first, name]
  end

  def key(bot) = "#{bot}-#{Server.db.execute("SELECT bot_token FROM users WHERE id = ?", [bot]).flatten.first}"

  # A mention as Rails writes it, which this app reads without checking the signature.
  def mention(id)
    sgid = [%({"_rails":{"data":"gid://campfire/User/#{id}?expires_in","pur":"attachable"}})].pack("m0")
    %(<action-text-attachment sgid="#{sgid}--0" content-type="application/vnd.campfire.mention"></action-text-attachment>)
  end

  def wait_for_reply(bot, room, seconds = 5)
    id = nil
    wait_until(seconds) { id = Server.db.execute("SELECT id FROM messages WHERE creator_id = ? AND room_id = ?", [bot, room]).flatten.first }
    id
  end

  def reply_body(id) = Server.db.execute("SELECT body FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = ?", [id]).flatten.first

  def job_states(message)
    Server.db.execute("SELECT payload, state FROM spin_jobs WHERE payload LIKE ?", ["#{message}:%"]).to_h { |payload, state| [payload.split(":").last.to_i, state] }
  end

  def wait_until(seconds = 5)
    (seconds * 20).times { yield ? (return true) : sleep(0.05) }
    raise "timed out"
  end

  def post_as_bot(room, key, text)
    req = Net::HTTP::Post.new("/rooms/#{room}/#{key}/messages")
    req["content-type"] = "text/html"
    req.body = text
    Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
  end
end

include WebhooksHelpers

describe "Webhooks" do
  before do
    name = "hookadmin#{SecureRandom.hex(4)}"
    person(name, role: 1)
    @admin = sign_in(name)
    @ada = sign_in("ada")
    @bots = BotServer.new
    @clients = []
  end

  after do
    @clients.each(&:close)
    @bots.close
  end

  it "a mention sends what rails sends and the text reply is posted" do
    bot, name = create_bot("text")
    tab = CableClient.new(Server.port, @ada).tap { |client| @clients << client }
    tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: get("/rooms/#{LOBBY}", as: @ada).body[/signed-stream-name="([^"]+)"/, 1])
    expect(tab.wait_type("confirm_subscription")).to be_truthy

    say(LOBBY, "<p>no mention, no call</p>", as: @ada)
    id = say(LOBBY, %(<p>ship &amp; tell #{mention(bot)} &lt;now&gt;</p>), as: @ada)
    sent = @bots.request
    expect([sent[:path], sent[:type]]).to eq(["/text", "application/json"])
    room_name = Server.db.execute("SELECT name FROM rooms WHERE id = ?", [LOBBY]).flatten.first
    html = Server.db.execute("SELECT body FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = ?", [id]).flatten.first
    expected = {"user" => {"id" => 1, "name" => "Ada"},
                "room" => {"id" => LOBBY, "name" => room_name, "path" => "/rooms/#{LOBBY}/#{key(bot)}/messages"},
                "message" => {"id" => id, "body" => {"html" => html, "plain" => "ship & tell  <now>"}, "path" => "/rooms/#{LOBBY}/@#{id}"}}
    expect(JSON.parse(sent[:body])).to eq(expected)
    expect(sent[:body]).to include(%(\\u003cp\\u003eship \\u0026amp; tell))

    reply = wait_for_reply(bot, LOBBY)
    expect(reply_body(reply)).to eq("Deployed <b>it</b>")
    expect(tab.wait { |frame| frame["message"].to_s.include?(%(id="message_#{reply}")) }).to(be_truthy, "the open page saw no reply")
    expect(@bots.request(0.5)).to(be_nil, "#{name}'s own reply called it again")
  end

  it "every bot in a direct room hears and bots never call bots" do
    bot, = create_bot("html")
    room = post("/rooms/directs", [["user_ids[]", bot]], as: @ada)["location"][%r{/rooms/(\d+)\z}, 1].to_i
    say(room, "<p>status?</p>", as: @ada)
    expect(@bots.request[:path]).to eq("/html")
    reply = wait_for_reply(bot, room)
    expect(reply_body(reply)).to eq("<p>Build <strong>passed</strong></p>")

    expect(post_as_bot(room, key(bot), "<p>on my own</p>").code).to eq("201")
    other, = create_bot("text")
    expect(post_as_bot(LOBBY, key(bot), %(<p>#{mention(other)} ping</p>)).code).to eq("201")
    expect(@bots.request(1.5)).to(be_nil, "a bot's message called a bot")
  end

  it "a file reply is posted as an attachment" do
    bot, = create_bot("image")
    say(LOBBY, %(<p>#{mention(bot)} chart</p>), as: @ada)
    expect(@bots.request).to be_truthy
    reply = wait_for_reply(bot, LOBBY)
    blob = Server.db.execute("SELECT b.filename, b.content_type FROM active_storage_attachments a JOIN active_storage_blobs b ON b.id = a.blob_id " \
                             "WHERE a.record_type = 'Message' AND a.record_id = ?", [reply])
    expect(blob).to eq([["attachment.png", "image/png"]])
    expect(get("/rooms/#{LOBBY}/messages/#{reply}", as: @ada).code).to eq("200")
  end

  it "a bot that takes too long gets the rails notice" do
    bot, = create_bot("slow")
    started = Time.now
    say(LOBBY, %(<p>#{mention(bot)} wake up</p>), as: @ada)
    expect(@bots.request).to be_truthy
    reply = wait_for_reply(bot, LOBBY, 15)
    expect(reply_body(reply)).to eq("Failed to respond within 7 seconds")
    expect(Time.now - started).to(be < 12)
  end

  it "failed redirected and empty answers post nothing" do
    bots = %w[ack error redirect].to_h { |path| [path, create_bot(path).first] }
    chat = say(LOBBY, "<p>#{bots.values.map { |bot| mention(bot) }.join(" ")} all of you</p>", as: @ada)
    expect(Array.new(3) { @bots.request[:path] }.sort).to eq(%w[/ack /error /redirect])
    expect(@bots.request(1)).to(be_nil, "a redirect was followed")
    wait_until { !job_states(chat).values.intersect?(%w[pending running]) }
    expect(bots.transform_values { |bot| job_states(chat)[bot] }).to eq({"ack" => "done", "error" => "done", "redirect" => "done"})
    bots.each_value { |bot| expect(Server.db.execute("SELECT COUNT(*) FROM messages WHERE creator_id = ?", [bot]).flatten).to eq([0]) }
  end

  # As upstream Campfire: a bot that can't be reached or answers too much gets a reply saying so.
  it "a bot that cant be reached or answers too much gets a notice" do
    closed = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    down, = create_bot("down")
    Server.db.execute("UPDATE webhooks SET url = ? WHERE user_id = ?", ["http://127.0.0.1:#{closed}/down", down])
    large, = create_bot("large")
    say(LOBBY, "<p>#{mention(down)} #{mention(large)} hello</p>", as: @ada)
    expect(reply_body(wait_for_reply(down, LOBBY))).to eq("Failed to respond")
    expect(reply_body(wait_for_reply(large, LOBBY))).to eq("Failed to respond with a file larger than 1 MB")
  end

  it "a job left from before a restart is delivered" do
    app = Server::Fresh.new
    db = app.db
    at = Server::NOW
    db.execute("INSERT INTO users (id, name, role, status, email_address, created_at, updated_at) VALUES (1, 'Ada', 0, 0, 'ada@example.test', ?, ?)", [at, at])
    db.execute("INSERT INTO users (id, name, role, status, bot_token, created_at, updated_at) VALUES (2, 'Waiter', 2, 0, 'abcdefabcdef', ?, ?)", [at, at])
    db.execute("INSERT INTO webhooks (user_id, url, created_at, updated_at) VALUES (2, ?, ?, ?)", [@bots.url("text"), at, at])
    db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (1, NULL, 'Rooms::Direct', 1, ?, ?)", [at, at])
    [1, 2].each { |user| db.execute("INSERT INTO memberships (room_id, user_id, created_at, updated_at) VALUES (1, ?, ?, ?)", [user, at, at]) }
    [[1, "first"], [2, "second"]].each do |id, text|
      db.execute("INSERT INTO messages (id, room_id, creator_id, client_message_id, created_at, updated_at) VALUES (?, 1, 1, ?, ?, ?)", [id, text, at, at])
      db.execute("INSERT INTO action_text_rich_texts (name, body, record_type, record_id, created_at, updated_at) VALUES ('body', ?, 'Message', ?, ?, ?)",
        ["<p>#{text}</p>", id, at, at])
      db.execute("INSERT INTO message_search_index (rowid, body) VALUES (?, ?)", [id, text])
    end
    now = (Time.now.to_f * 1000).to_i
    # One never started, and one whose process died while it ran.
    db.execute("INSERT INTO spin_jobs (key, handler, payload, payload_version, state, run_at, max_attempts, created_at, updated_at) " \
               "VALUES ('webhook-1-2', 'webhook', '1:2', 1, 'pending', ?, 3, ?, ?)", [now, now, now])
    db.execute("INSERT INTO spin_jobs (key, handler, payload, payload_version, state, run_at, attempts, max_attempts, lease_token, lease_until, created_at, updated_at) " \
               "VALUES ('webhook-2-2', 'webhook', '2:2', 1, 'running', ?, 1, 3, 'gone', ?, ?, ?)", [now, now - 1, now, now])
    app.start
    expect(Array.new(2) { @bots.request[:path] }).to eq(["/text", "/text"])
    replies = nil
    wait_until { (replies = db.execute("SELECT client_message_id FROM messages WHERE creator_id = 2 ORDER BY id").flatten).size == 2 }
    expect(replies.sort).to eq(%w[webhook-1 webhook-2])
    # A job is done once its reply is in, a moment after it.
    wait_until { db.execute("SELECT state FROM spin_jobs ORDER BY id").flatten == %w[done done] }
  ensure
    app&.stop
  end
end
