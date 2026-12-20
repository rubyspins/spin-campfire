require "json"
require "openssl"
require "securerandom"
require "socket"
require "test_helper"
require_relative "../campfire/push"

# Web Push, against a second app with VAPID keys and a push service in this process that
# decrypts what it is sent, as a browser does.
class PushTest < CampfireTest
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
      @p256dh = Campfire::Push.encode64(@key.public_key.to_octet_string(:uncompressed))
      @auth = Campfire::Push.encode64(SecureRandom.random_bytes(16))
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
      ikm = hkdf(shared, Campfire::Push.decode64(@auth), "WebPush: info\x00".b + client + server, 32)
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
  VAPID_PUBLIC = Campfire::Push.encode64(VAPID.public_key.to_octet_string(:uncompressed))
  VAPID_PRIVATE = Campfire::Push.encode64(VAPID.private_key.to_s(2).rjust(32, "\x00"))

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
      Minitest.after_run { app.stop }
      app
    end
  end

  def setup
    @app = PushTest.app
    @service = PushService.new
    @app.db.execute("DELETE FROM push_subscriptions")
    @app.db.execute("UPDATE memberships SET involvement = 'mentions', connected_at = NULL")
    @ada = sign_in("ada")
  end

  def teardown = @service.close

  def request(method, path, as: nil, form: nil, headers: {}, json: nil, port: @app.port)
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
    refute_equal "500", res.code, "#{method} #{path}\n#{@app.log.lines.last(5).join}"
    res
  end

  def test_the_rfc_8291_example
    push = Campfire::Push
    scalar = push.number(push.decode64("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"))
    body = push.encrypt("When I grow up, I want to be a watermelon",
      "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4", "BTBZMqHH6r4Tts7J_aSIgg",
      push.decode64("DGv6ra1nlYgDCS1FRnbzlw"), scalar)
    assert_equal "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN",
      push.encode64(body)
  end

  def test_a_browser_subscribes_once_and_only_on_a_push_service
    browser = Browser.new
    fields = {endpoint: "https://fcm.googleapis.com/fcm/send/abc", p256dh_key: browser.p256dh, auth_key: browser.auth}
    2.times { assert_equal "200", subscribe(fields, user_agent: "Mozilla/5.0 (Macintosh) Firefox/140.0").code }
    assert_equal [["https://fcm.googleapis.com/fcm/send/abc", "Mozilla/5.0 (Macintosh) Firefox/140.0"]],
      @app.db.execute("SELECT endpoint, user_agent FROM push_subscriptions WHERE user_id = 1")
    ["http://fcm.googleapis.com/x", "https://fcm.googleapis.com:8443/x", "https://attacker.example.com/fcm.googleapis.com",
     "https://fcm.googleapis.com.attacker.example/x", "https://user@fcm.googleapis.com/x", ""].each do |endpoint|
      assert_equal "422", subscribe(fields.merge(endpoint: endpoint)).code, endpoint
    end
    assert_equal "200", subscribe(fields.merge(endpoint: "https://wns2-par02p.notify.windows.com/w/?token=x")).code
    assert_equal "422", subscribe(fields.merge(p256dh_key: "BAAA")).code
    assert_equal "422", subscribe(fields.merge(auth_key: "short")).code
    assert_equal "422", request(:Post, "/users/me/push_subscriptions", as: @ada, json: {endpoint: "x"}).code
    assert_equal "401", request(:Post, "/users/me/push_subscriptions", json: {push_subscription: fields}).code
    assert_equal [2], @app.db.execute("SELECT COUNT(*) FROM push_subscriptions").flatten
  end

  def test_the_subscriptions_page_lists_tests_and_deletes
    mine = subscription(1, "ok/ada")
    theirs = subscription(2, "ok/eve")
    page = request(:Get, "/users/me/push_subscriptions", as: @ada)
    assert_equal "200", page.code
    assert_includes page.body, @service.url("ok/ada")
    refute_includes page.body, @service.url("ok/eve")
    assert_equal "/users/me/push_subscriptions", request(:Post, "/users/me/push_subscriptions/#{mine}/test_notifications", as: @ada)["location"]
    sent = @service.request
    assert_equal "/ok/ada", sent[:path]
    notification = @browsers[mine].read(sent[:body])
    assert_equal "Campfire Test", notification["title"]
    assert_match(/\A\h{8}-/, notification["options"]["body"])
    assert_equal "/users/me/push_subscriptions", notification["options"]["data"]["path"]
    assert_equal "404", request(:Post, "/users/me/push_subscriptions/#{theirs}/test_notifications", as: @ada).code
    assert_equal "303", request(:Delete, "/users/me/push_subscriptions/#{theirs}", as: @ada).code
    assert_equal "303", request(:Delete, "/users/me/push_subscriptions/#{mine}", as: @ada).code
    assert_equal [theirs], @app.db.execute("SELECT id FROM push_subscriptions").flatten
  end

  def test_a_message_notifies_who_follows_everything_or_is_mentioned_and_is_away
    subscriptions = (1..5).to_h { |user| [user, subscription(user, "ok/#{user}")] }
    involve(2, "everything") # Eve
    involve(4, "mentions")   # Cy, mentioned below
    involve(5, "everything") # Dee, who has the room open
    @app.db.execute("UPDATE memberships SET connected_at = ? WHERE user_id = 5", [now])
    involve(3, "mentions")   # Bob, not mentioned
    say(1, "<p>Hello #{mention(4)} and all</p>", as: @ada)
    sent = Array.new(2) { @service.request }.sort_by { |request| request[:path] }
    assert_nil @service.request(1.5), "only Eve and Cy"
    assert_equal ["/ok/2", "/ok/4"], sent.map { |request| request[:path] }
    eve = @browsers[subscriptions[2]].read(sent[0][:body])
    assert_equal "Lobby", eve["title"]
    assert_match(/\AAda: Hello .*Cy.* and all\z/, eve["options"]["body"])
    data = eve["options"]["data"]
    assert_equal ["/rooms/1", 1, 1], [data["path"], data["room_id"], data["badge"]]
    assert_in_delta Time.now.to_f, data["at"], 30
    assert_equal "/account/logo", eve["options"]["icon"]
    assert_equal "Lobby", @browsers[subscriptions[4]].read(sent[1][:body])["title"]
    assert_vapid sent[0][:headers]
  end

  def test_a_direct_message_reaches_the_other_person_with_the_author_as_title
    eve = subscription(2, "ok/eve")
    subscription(1, "ok/ada")
    at = Server::NOW
    @app.db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (2, NULL, 'Rooms::Direct', 1, ?, ?)", [at, at])
    [1, 2].each { |user| @app.db.execute("INSERT INTO memberships (room_id, user_id, involvement, created_at, updated_at) VALUES (2, ?, 'everything', ?, ?)", [user, at, at]) }
    say(2, "<p>#{"word " * 60}</p>", as: @ada)
    sent = @service.request
    assert_nil @service.request(1.5), "never the author"
    notification = @browsers[eve].read(sent[:body])
    assert_equal "Ada", notification["title"]
    assert_equal 200, notification["options"]["body"].length
    assert notification["options"]["body"].end_with?("…")
    assert_equal "/rooms/2", notification["options"]["data"]["path"]
  ensure
    @app.db.execute("DELETE FROM memberships WHERE room_id = 2")
    @app.db.execute("DELETE FROM rooms WHERE id = 2")
  end

  def test_a_subscription_the_service_forgot_is_deleted
    gone = subscription(2, "gone/eve")
    missing = subscription(3, "missing/bob")
    kept = subscription(4, "refused/cy")
    [2, 3, 4].each { |user| involve(user, "everything") }
    say(1, "<p>Anyone?</p>", as: @ada)
    assert_equal %w[/gone/eve /missing/bob /refused/cy], Array.new(3) { @service.request[:path] }.sort
    wait_until { @app.db.execute("SELECT id FROM push_subscriptions ORDER BY id").flatten == [kept] }
    wait_until { job_state(kept) == "failed" }
    assert_equal %w[done done], [gone, missing].map { |id| job_state(id) }
  end

  def test_a_busy_or_broken_service_is_asked_again
    busy = subscription(2, "busy/eve")
    broken = subscription(3, "broken/bob")
    [2, 3].each { |user| involve(user, "everything") }
    say(1, "<p>Again</p>", as: @ada)
    paths = Array.new(4) { @service.request(10)[:path] }
    assert_equal %w[/broken/bob /broken/bob /busy/eve /busy/eve], paths.sort
    wait_until { [job_state(busy), job_state(broken)] == %w[done done] }
    assert_equal [[4, 2], [4, 2]], [busy, broken].map { |id| @app.db.execute("SELECT max_attempts, attempts FROM spin_jobs WHERE payload LIKE ?", ["%:#{id}"]).first }
  end

  def test_a_slow_service_does_not_hold_up_chat
    slow = subscription(2, "slow/eve")
    involve(2, "everything")
    say(1, "<p>One</p>", as: @ada)
    assert_equal "/slow/eve", @service.request[:path]
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    say(1, "<p>Two</p>", as: @ada)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1
    assert_equal "running", job_state(slow, "push-%-#{slow}")
    wait_until { job_state(slow, "push-%-#{slow}") == "done" }
  end

  def test_signing_out_with_an_endpoint_removes_that_subscription
    subscription(1, "ok/phone")
    laptop = subscription(1, "ok/laptop")
    assert_equal "303", request(:Delete, "/session", as: @ada, form: {"push_subscription_endpoint" => @service.url("ok/phone")}).code
    assert_equal [laptop], @app.db.execute("SELECT id FROM push_subscriptions").flatten
  end

  def test_without_keys_there_is_no_push
    eve = sign_in_main("eve")
    [[:Get, "/users/me/push_subscriptions"], [:Post, "/users/me/push_subscriptions"],
     [:Delete, "/users/me/push_subscriptions/1"], [:Post, "/users/me/push_subscriptions/1/test_notifications"]].each do |method, path|
      assert_equal "404", request(method, path, as: eve, port: Server.port, json: {}).code, path
    end
    room = request(:Get, "/rooms/#{LOBBY}", as: eve, port: Server.port).body
    refute_includes room, "vapid-public-key"
    refute_includes room, "notifications#attemptToSubscribe"
    refute_includes room, "push-subscription-sync"
    assert_includes room, %(src="/rooms/#{LOBBY}/involvement")
    keyed = request(:Get, "/rooms/1", as: @ada).body
    assert_includes keyed, %(<meta name="vapid-public-key" content="#{VAPID_PUBLIC}">)
    assert_includes keyed, "notifications#attemptToSubscribe"
    # Every page posts the browser's subscription again once per session, named without its token.
    marker = keyed[/data-push-subscription-sync-session-value="(\h{64})"/, 1]
    refute_nil marker
    refute_includes keyed, @ada.split("=", 2).last
  end

  private

  def subscribe(fields, user_agent: "Mozilla/5.0")
    request(:Post, "/users/me/push_subscriptions", as: @ada, json: {push_subscription: fields}, headers: {user_agent: user_agent})
  end

  # A subscription for user to the push service at path, and its id.
  def subscription(user, path)
    browser = Browser.new
    @app.db.execute("INSERT INTO push_subscriptions (user_id, endpoint, p256dh_key, auth_key, user_agent, created_at, updated_at) VALUES (?, ?, ?, ?, 'test', ?, ?)",
      [user, @service.url(path), browser.p256dh, browser.auth, now, now])
    id = @app.db.last_insert_row_id
    (@browsers ||= {})[id] = browser
    id
  end

  def involve(user, involvement) = @app.db.execute("UPDATE memberships SET involvement = ? WHERE user_id = ? AND room_id = 1", [involvement, user])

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
    @app.db.execute("SELECT state FROM spin_jobs WHERE handler = 'push' AND payload LIKE ? AND key LIKE ? ORDER BY id",
      ["%:#{subscription}", key]).flatten.first
  end

  # The Authorization header is RFC 8292's, signed with the app's key for this service.
  def assert_vapid(headers)
    assert_equal %w[aes128gcm high 2419200], [headers["content-encoding"], headers["urgency"], headers["ttl"]]
    token, key = headers["authorization"].match(/\Avapid t=([^,]+), k=(\S+)\z/).captures
    assert_equal VAPID_PUBLIC, key
    head, claims, signature = token.split(".")
    assert_equal({"typ" => "JWT", "alg" => "ES256"}, JSON.parse(Campfire::Push.decode64(head)))
    claims = JSON.parse(Campfire::Push.decode64(claims))
    assert_equal "http://127.0.0.1:#{@service.port}", claims["aud"]
    assert_equal "mailto:ada@example.test", claims["sub"]
    assert_in_delta Time.now.to_i + (12 * 3600), claims["exp"], 60
    raw = Campfire::Push.decode64(signature)
    der = OpenSSL::ASN1::Sequence([OpenSSL::ASN1::Integer(OpenSSL::BN.new(raw[0, 32], 2)), OpenSSL::ASN1::Integer(OpenSSL::BN.new(raw[32, 32], 2))]).to_der
    assert VAPID.verify("SHA256", der, "#{head}.#{token.split(".")[1]}")
  end

  def wait_until(seconds = 10)
    (seconds * 20).times { yield ? (return pass) : sleep(0.05) }
    flunk "timed out"
  end
end
