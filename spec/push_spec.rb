require "json"
require "openssl"
require "securerandom"
require "socket"
require "spin_webpush"
require "spec_helper"

# Web Push, against a second app with VAPID keys and a push service in this process that
# decrypts what it is sent, as a browser does.
module PushHelpers
  # A push service. The path's first part picks the answer; every request is kept.
  class PushService
    attr_reader :port

    def initialize
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @requests = Queue.new
      @seen = Hash.new(0)
      @lock = Mutex.new
      @thread = Thread.new { loop { Thread.new(@server.accept) { |client| serve(client) } } }
    end

    def url(path) = "http://127.0.0.1:#{@port}/#{path}"

    def close
      @thread.kill
      @server.close
    end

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
      times = @lock.synchronize { @seen[path] += 1 }
      @requests << {path: path, headers: headers, body: body}
      status = case path.split("/")[1]
               when "gone" then 410
               when "missing" then 404
               when "busy" then times == 1 ? 429 : 201
               when "broken" then times == 1 ? 503 : 201
               when "refused" then 400
               when "slow" then (sleep 3
                                 201)
               else 201
               end
      client.write("HTTP/1.1 #{status} X\r\ncontent-length: 0\r\nretry-after: 0\r\nconnection: close\r\n\r\n")
    rescue IOError, SystemCallError
      nil
    ensure
      client.close
    end
  end

  # A browser's subscription: its key pair and auth secret, and how it reads a notification.
  class Browser
    attr_reader :p256dh, :auth

    def initialize
      @key = OpenSSL::PKey::EC.generate("prime256v1")
      @p256dh = SpinWebPush::Codec.base64url(@key.public_key.to_octet_string(:uncompressed))
      @auth = SpinWebPush::Codec.base64url(SecureRandom.random_bytes(16))
    end

    # RFC 8291 from the receiving end.
    def read(body)
      salt = body.byteslice(0, 16)
      assert_header = body.byteslice(16, 5)
      raise "record size" unless assert_header == "\x00\x00\x10\x00\x41".b

      server = body.byteslice(21, 65)
      sealed = body.byteslice(86, body.bytesize - 86)
      group = @key.group
      shared = @key.dh_compute_key(OpenSSL::PKey::EC::Point.new(group, server))
      client = @key.public_key.to_octet_string(:uncompressed)
      ikm = hkdf(shared, SpinWebPush::Codec.from_base64url(@auth), "WebPush: info\x00".b + client + server, 32)
      cipher = OpenSSL::Cipher.new("aes-128-gcm").decrypt
      cipher.key = hkdf(ikm, salt, "Content-Encoding: aes128gcm\x00".b, 16)
      cipher.iv = hkdf(ikm, salt, "Content-Encoding: nonce\x00".b, 12)
      cipher.auth_tag = sealed.byteslice(sealed.bytesize - 16, 16)
      cipher.auth_data = ""
      plain = cipher.update(sealed.byteslice(0, sealed.bytesize - 16)) + cipher.final
      raise "padding" unless plain.end_with?("\x02")

      JSON.parse(plain.chomp("\x02").force_encoding(Encoding::UTF_8))
    end

    def hkdf(ikm, salt, info, length) = OpenSSL::KDF.hkdf(ikm, salt: salt, info: info, length: length, hash: "SHA256")
  end

  VAPID = OpenSSL::PKey::EC.generate("prime256v1")
  VAPID_PUBLIC = SpinWebPush::Codec.base64url(VAPID.public_key.to_octet_string(:uncompressed))
  VAPID_PRIVATE = SpinWebPush::Codec.base64url(VAPID.private_key.to_s(2).rjust(32, "\x00"))

  # The app with keys, shared by these tests: Ada, Eve, Bob, Cy and Dee in Lobby.
  def self.app
    @app ||= begin
      app = Server::Fresh.new("DISABLE_SSL" => "true", "VAPID_PUBLIC_KEY" => VAPID_PUBLIC, "VAPID_PRIVATE_KEY" => VAPID_PRIVATE)
      digest = BCrypt::Password.create(Server::PASSWORD, cost: 5).to_s
      at = Server::NOW
      %w[Ada Eve Bob Cy Dee].each.with_index(1) do |name, id|
        app.db.execute("INSERT INTO users (id, name, role, status, email_address, password_digest, created_at, updated_at) VALUES (?, ?, ?, 0, ?, ?, ?, ?)",
          [id, name, id == 1 ? 1 : 0, "#{name.downcase}@example.test", digest, at, at])
      end
      app.db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (1, 'Lobby', 'Rooms::Open', 1, ?, ?)", [at, at])
      (1..5).each { |user| app.db.execute("INSERT INTO memberships (room_id, user_id, created_at, updated_at) VALUES (1, ?, ?, ?)", [user, at, at]) }
      app.db.execute("INSERT INTO accounts (name, join_code, created_at, updated_at) VALUES ('Campfire', 'join', ?, ?)", [at, at])
      app.start
      SpinSpec.after_suite { app.stop }
      app
    end
  end

  def request(method, path, as: nil, form: nil, headers: {}, json: nil, port: app.port)
    req = Net::HTTP.const_get(method).new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    req.set_form_data(form) if form
    if json
      (req["content-type"] = "application/json"
       req.body = JSON.generate(json))
    end
    res = Net::HTTP.start("127.0.0.1", port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    expect(res.code).not_to(eq("500"), "#{method} #{path}\n#{app.log.lines.last(5).join}")
    res
  end

  def subscribe(fields, user_agent: "Mozilla/5.0")
    request(:Post, "/users/me/push_subscriptions", as: ada, json: {push_subscription: fields}, headers: {user_agent: user_agent})
  end

  # A subscription for user to the push service at path, and its id.
  def subscription(user, path)
    browser = Browser.new
    app.db.execute("INSERT INTO push_subscriptions (user_id, endpoint, p256dh_key, auth_key, user_agent, created_at, updated_at) VALUES (?, ?, ?, ?, 'test', ?, ?)",
      [user, service.url(path), browser.p256dh, browser.auth, now, now])
    id = app.db.last_insert_row_id
    (@browsers ||= {})[id] = browser
    id
  end

  def involve(user, involvement) = app.db.execute("UPDATE memberships SET involvement = ? WHERE user_id = ? AND room_id = 1", [involvement, user])

  def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

  def sign_in_main(name)
    res = request(:Post, "/session", form: {email_address: "#{name}@example.test", password: Server::PASSWORD}, port: Server.port)
    res["set-cookie"].split(";").first
  end

  def mention(id)
    sgid = [%({"_rails":{"data":"gid://campfire/User/#{id}?expires_in","pur":"attachable"}})].pack("m0")
    %(<action-text-attachment sgid="#{sgid}--0" content-type="application/vnd.campfire.mention"></action-text-attachment>)
  end

  # The first job for subscription, or the first whose key is like key.
  def job_state(subscription, key = "%")
    app.db.execute("SELECT state FROM spin_jobs WHERE handler = 'push' AND payload LIKE ? AND key LIKE ? ORDER BY id",
      ["%:#{subscription}", key]).flatten.first
  end

  # The Authorization header is RFC 8292's, signed with the app's key for this service.
  def assert_vapid(headers)
    expect([headers["content-encoding"], headers["urgency"], headers["ttl"]]).to eq(%w[aes128gcm high 2419200])
    token, key = headers["authorization"].match(/\Avapid t=([^,]+), k=(\S+)\z/).captures
    expect(key).to eq(VAPID_PUBLIC)
    head, claims, signature = token.split(".")
    expect(JSON.parse(SpinWebPush::Codec.from_base64url(head))).to eq({"typ" => "JWT", "alg" => "ES256"})
    claims = JSON.parse(SpinWebPush::Codec.from_base64url(claims))
    expect(claims["aud"]).to eq("http://127.0.0.1:#{service.port}")
    expect(claims["sub"]).to eq("mailto:ada@example.test")
    expect(claims["exp"]).to be_within(60).of(Time.now.to_i + 12 * 3600)
    raw = SpinWebPush::Codec.from_base64url(signature)
    der = OpenSSL::ASN1::Sequence([OpenSSL::ASN1::Integer(OpenSSL::BN.new(raw[0, 32], 2)), OpenSSL::ASN1::Integer(OpenSSL::BN.new(raw[32, 32], 2))]).to_der
    expect(VAPID.verify("SHA256", der, "#{head}.#{token.split(".")[1]}")).to be_truthy
  end

  def wait_until(seconds = 10)
    (seconds * 20).times { yield ? (return true) : sleep(0.05) }
    raise "timed out"
  end
end

include PushHelpers

describe "Push notifications" do
  let(:app) { PushHelpers.app }
  let(:service) { PushService.new }
  let(:ada) { sign_in("ada") }
  before do
    app.db.execute("DELETE FROM push_subscriptions")
    app.db.execute("UPDATE memberships SET involvement = 'mentions', connected_at = NULL")
  end
  after { service.close }

  context "subscribing" do
    it "keeps one subscription per browser, and only on a push service" do
      browser = Browser.new
      fields = {endpoint: "https://fcm.googleapis.com/fcm/send/abc", p256dh_key: browser.p256dh, auth_key: browser.auth}
      2.times { expect(subscribe(fields, user_agent: "Mozilla/5.0 (Macintosh) Firefox/140.0").code).to eq("200") }
      expect(app.db.execute("SELECT endpoint, user_agent FROM push_subscriptions WHERE user_id = 1")).to eq([["https://fcm.googleapis.com/fcm/send/abc", "Mozilla/5.0 (Macintosh) Firefox/140.0"]])
      ["http://fcm.googleapis.com/x", "https://fcm.googleapis.com:8443/x", "https://attacker.example.com/fcm.googleapis.com",
       "https://fcm.googleapis.com.attacker.example/x", "https://user@fcm.googleapis.com/x", ""].each do |endpoint|
        expect(subscribe(fields.merge(endpoint: endpoint)).code).to(eq("422"), endpoint)
      end
      expect(subscribe(fields.merge(endpoint: "https://wns2-par02p.notify.windows.com/w/?token=x")).code).to eq("200")
      expect(subscribe(fields.merge(p256dh_key: "BAAA")).code).to eq("422")
      expect(subscribe(fields.merge(auth_key: "short")).code).to eq("422")
      expect(request(:Post, "/users/me/push_subscriptions", as: ada, json: {endpoint: "x"}).code).to eq("422")
      expect(request(:Post, "/users/me/push_subscriptions", json: {push_subscription: fields}).code).to eq("401")
      expect(app.db.execute("SELECT COUNT(*) FROM push_subscriptions").flatten).to eq([2])
    end

    it "lists, tests and deletes subscriptions" do
      mine = subscription(1, "ok/ada")
      theirs = subscription(2, "ok/eve")
      page = request(:Get, "/users/me/push_subscriptions", as: ada)
      expect(page.code).to eq("200")
      expect(page.body).to include(service.url("ok/ada"))
      expect(page.body).not_to include(service.url("ok/eve"))
      expect(request(:Post, "/users/me/push_subscriptions/#{mine}/test_notifications", as: ada)["location"]).to eq("/users/me/push_subscriptions")
      sent = service.request
      expect(sent[:path]).to eq("/ok/ada")
      notification = @browsers[mine].read(sent[:body])
      expect(notification["title"]).to eq("Campfire Test")
      expect(notification["options"]["body"]).to match(/\A\h{8}-/)
      expect(notification["options"]["data"]["path"]).to eq("/users/me/push_subscriptions")
      expect(request(:Post, "/users/me/push_subscriptions/#{theirs}/test_notifications", as: ada).code).to eq("404")
      expect(request(:Delete, "/users/me/push_subscriptions/#{theirs}", as: ada).code).to eq("303")
      expect(request(:Delete, "/users/me/push_subscriptions/#{mine}", as: ada).code).to eq("303")
      expect(app.db.execute("SELECT id FROM push_subscriptions").flatten).to eq([theirs])
    end

    it "removes the browser's subscription on signing out" do
      subscription(1, "ok/phone")
      laptop = subscription(1, "ok/laptop")
      expect(request(:Delete, "/session", as: ada, form: {"push_subscription_endpoint" => service.url("ok/phone")}).code).to eq("303")
      expect(app.db.execute("SELECT id FROM push_subscriptions").flatten).to eq([laptop])
    end
  end

  context "sending" do
    it "notifies people who are away and follow everything or are mentioned" do
      subscriptions = (1..5).to_h { |user| [user, subscription(user, "ok/#{user}")] }
      involve(2, "everything") # Eve
      involve(4, "mentions")   # Cy, mentioned below
      involve(5, "everything") # Dee, who has the room open
      app.db.execute("UPDATE memberships SET connected_at = ? WHERE user_id = 5", [now])
      involve(3, "mentions")   # Bob, not mentioned
      say(1, "<p>Hello #{mention(4)} and all</p>", as: ada)
      sent = Array.new(2) { service.request }.sort_by { |request| request[:path] }
      expect(service.request(1.5)).to(be_nil, "only Eve and Cy")
      expect(sent.map { |request| request[:path] }).to eq(["/ok/2", "/ok/4"])
      eve = @browsers[subscriptions[2]].read(sent[0][:body])
      expect(eve["title"]).to eq("Lobby")
      expect(eve["options"]["body"]).to match(/\AAda: Hello .*Cy.* and all\z/)
      data = eve["options"]["data"]
      expect([data["path"], data["room_id"], data["badge"]]).to eq(["/rooms/1", 1, 1])
      expect(data["at"]).to be_within(30).of(Time.now.to_f)
      expect(eve["options"]["icon"]).to eq("/account/logo")
      expect(@browsers[subscriptions[4]].read(sent[1][:body])["title"]).to eq("Lobby")
      assert_vapid sent[0][:headers]
    end

    it "titles a direct message with its author" do
      eve = subscription(2, "ok/eve")
      subscription(1, "ok/ada")
      at = Server::NOW
      app.db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (2, NULL, 'Rooms::Direct', 1, ?, ?)", [at, at])
      [1, 2].each { |user| app.db.execute("INSERT INTO memberships (room_id, user_id, involvement, created_at, updated_at) VALUES (2, ?, 'everything', ?, ?)", [user, at, at]) }
      say(2, "<p>#{"word " * 60}</p>", as: ada)
      sent = service.request
      expect(service.request(1.5)).to(be_nil, "never the author")
      notification = @browsers[eve].read(sent[:body])
      expect(notification["title"]).to eq("Ada")
      expect(notification["options"]["body"].length).to eq(200)
      expect(notification["options"]["body"].end_with?("…")).to be_truthy
      expect(notification["options"]["data"]["path"]).to eq("/rooms/2")
    ensure
      app.db.execute("DELETE FROM memberships WHERE room_id = 2")
      app.db.execute("DELETE FROM rooms WHERE id = 2")
    end

    it "deletes a subscription the service forgot" do
      gone = subscription(2, "gone/eve")
      missing = subscription(3, "missing/bob")
      kept = subscription(4, "refused/cy")
      [2, 3, 4].each { |user| involve(user, "everything") }
      say(1, "<p>Anyone?</p>", as: ada)
      expect(Array.new(3) { service.request[:path] }.sort).to eq(%w[/gone/eve /missing/bob /refused/cy])
      wait_until { app.db.execute("SELECT id FROM push_subscriptions ORDER BY id").flatten == [kept] }
      wait_until { job_state(kept) == "failed" }
      expect([gone, missing].map { |id| job_state(id) }).to eq(%w[done done])
    end

    it "asks a busy or broken service again" do
      busy = subscription(2, "busy/eve")
      broken = subscription(3, "broken/bob")
      [2, 3].each { |user| involve(user, "everything") }
      say(1, "<p>Again</p>", as: ada)
      paths = Array.new(4) { service.request(10)[:path] }
      expect(paths.sort).to eq(%w[/broken/bob /broken/bob /busy/eve /busy/eve])
      wait_until { [job_state(busy), job_state(broken)] == %w[done done] }
      expect([busy, broken].map { |id| app.db.execute("SELECT max_attempts, attempts FROM spin_jobs WHERE payload LIKE ?", ["%:#{id}"]).first }).to eq([[4, 2], [4, 2]])
    end

    it "does not let a slow service hold up chat" do
      slow = subscription(2, "slow/eve")
      involve(2, "everything")
      say(1, "<p>One</p>", as: ada)
      expect(service.request[:path]).to eq("/slow/eve")
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      say(1, "<p>Two</p>", as: ada)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to(be < 1)
      expect(job_state(slow, "push-%-#{slow}")).to eq("running")
      wait_until { job_state(slow, "push-%-#{slow}") == "done" }
    end
  end

  it "is off without keys" do
    eve = sign_in_main("eve")
    [[:Get, "/users/me/push_subscriptions"], [:Post, "/users/me/push_subscriptions"],
     [:Delete, "/users/me/push_subscriptions/1"], [:Post, "/users/me/push_subscriptions/1/test_notifications"]].each do |method, path|
      expect(request(method, path, as: eve, port: Server.port, json: {}).code).to(eq("404"), path)
    end
    room = request(:Get, "/rooms/#{LOBBY}", as: eve, port: Server.port).body
    expect(room).not_to include("vapid-public-key")
    expect(room).not_to include("notifications#attemptToSubscribe")
    expect(room).not_to include("push-subscription-sync")
    expect(room).to include(%(src="/rooms/#{LOBBY}/involvement"))
    keyed = request(:Get, "/rooms/1", as: ada).body
    expect(keyed).to include(%(<meta name="vapid-public-key" content="#{VAPID_PUBLIC}">))
    expect(keyed).to include("notifications#attemptToSubscribe")
    # Every page posts the browser's subscription again once per session, named without its token.
    marker = keyed[/data-push-subscription-sync-session-value="(\h{64})"/, 1]
    expect(marker).not_to be_nil
    expect(keyed).not_to include(ada.split("=", 2).last)
  end
end
