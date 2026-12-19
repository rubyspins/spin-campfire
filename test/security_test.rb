# frozen_string_literal: true

require "json"
require "openssl"
require "test_helper"
%w[vendor/road vendor/spinoff vendor/spin-jobs].each { |dir| $LOAD_PATH.unshift(File.join(Server::ROOT, dir)) }
require_relative "../campfire/addresses"

# What a hostile person, bot or site tried, each kept as the test that closed it.
class SecurityTest < CampfireTest
  # A client on the internet names any address it likes in X-Forwarded-For. Only a proxy's
  # word counts, so a wrong password can't be guessed from a new address each time.
  def test_sign_in_limits_and_bans_go_by_the_peer_unless_a_proxy_forwarded_it
    assert_equal "192.0.2.2", Campfire::Addresses.client("192.0.2.2", "203.0.113.7")
    assert_equal "2001:db8::5", Campfire::Addresses.client("2001:db8::5", "203.0.113.7")
    %w[127.0.0.1 ::1 10.0.0.2 172.17.0.1 192.168.1.1 fd00::1].each do |proxy|
      assert_equal "203.0.113.7", Campfire::Addresses.client(proxy, "203.0.113.7"), proxy
    end
    assert_equal "203.0.113.7", Campfire::Addresses.client("", "203.0.113.7")
    # The server hands requests their peer only with request ids on.
    refute_nil get("/up")["x-request-id"]
  end

  # The transfer page submits itself to its own address. One that decodes to another path
  # would let a link change a signed-in person's settings with a same-origin request.
  def test_the_transfer_page_posts_only_to_a_transfer
    cookie = sign_in("eve")
    page = get("/session/transfers/..%2f..%2frooms%2f2%2finvolvement%3finvolvement%3dinvisible", as: cookie)
    assert_equal "404", page.code
    refute_includes page.body.to_s, "../"
    token = get("/users/me/profile", as: cookie).body[%r{/session/transfers/([^"]+)"}, 1]
    assert_includes get("/session/transfers/#{token}").body, %(action="/session/transfers/#{token}")
  end

  # Every message goes to every subscription of everyone who follows the room.
  def test_one_person_keeps_at_most_twenty_push_subscriptions
    app = SecurityTest.push_app
    cookie = raw_post("/session", {email_address: "ada@example.test", password: Server::PASSWORD}, port: app.port)["set-cookie"].split(";").first
    key = OpenSSL::PKey::EC.generate("prime256v1").public_key.to_octet_string(:uncompressed)
    p256dh = [key].pack("m0").tr("+/", "-_").delete("=")
    auth = [OpenSSL::Random.random_bytes(16)].pack("m0").tr("+/", "-_").delete("=")
    25.times do |n|
      fields = {endpoint: "https://fcm.googleapis.com/fcm/send/#{n}", p256dh_key: p256dh, auth_key: auth}
      assert_equal "200", subscribe(app, cookie, fields).code
    end
    endpoints = app.db.execute("SELECT endpoint FROM push_subscriptions ORDER BY id").flatten
    assert_equal (5..24).map { |n| "https://fcm.googleapis.com/fcm/send/#{n}" }, endpoints
  end

  private

  def raw_post(path, form = {}, port: Server.port, **headers)
    req = Net::HTTP::Post.new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req.set_form_data(form)
    Net::HTTP.start("127.0.0.1", port) { |http| http.request(req) }
  end

  def subscribe(app, cookie, fields)
    req = Net::HTTP::Post.new("/users/me/push_subscriptions")
    req["cookie"] = cookie
    req["content-type"] = "application/json"
    req.body = JSON.generate({push_subscription: fields})
    Net::HTTP.start("127.0.0.1", app.port) { |http| http.request(req) }
  end

  # A second app with Web Push on, and Ada as its administrator.
  def self.push_app
    @push_app ||= begin
      vapid = OpenSSL::PKey::EC.generate("prime256v1")
      encode = ->(bytes) { [bytes].pack("m0").tr("+/", "-_").delete("=") }
      app = Server::Fresh.new("DISABLE_SSL" => "true", "VAPID_PUBLIC_KEY" => encode.call(vapid.public_key.to_octet_string(:uncompressed)),
        "VAPID_PRIVATE_KEY" => encode.call(vapid.private_key.to_s(2).rjust(32, "\x00")))
      digest = BCrypt::Password.create(Server::PASSWORD, cost: 5).to_s
      app.db.execute("INSERT INTO users (id, name, role, status, email_address, password_digest, created_at, updated_at) VALUES (1, 'Ada', 1, 0, 'ada@example.test', ?, ?, ?)",
        [digest, Server::NOW, Server::NOW])
      app.db.execute("INSERT INTO accounts (name, join_code, created_at, updated_at) VALUES ('Campfire', 'join', ?, ?)", [Server::NOW, Server::NOW])
      app.start
      Minitest.after_run { app.stop }
      app
    end
  end
end
