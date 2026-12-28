require "json"
require "openssl"
require "road"
require "spec_helper"

# What a hostile person, bot or site tried, each kept as the test that closed it.
module SecurityHelpers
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
    req.body = JSON.generate({ push_subscription: fields })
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
      app.db[:users].insert(id: 1, name: "Ada", role: 1, status: 0, email_address: "ada@example.test", password_digest: digest, created_at: Server::NOW, updated_at: Server::NOW)
      app.db[:accounts].insert(name: "Campfire", join_code: "join", created_at: Server::NOW, updated_at: Server::NOW)
      app.start
      SpinSpec.after_suite { app.stop }
      app
    end
  end
end

include SecurityHelpers

describe "Security" do
  # A client on the internet names any address it likes in X-Forwarded-For. Only a proxy's
  # word counts, so a wrong password can't be guessed from a new address each time.
  it "counts sign-ins and bans by the peer unless a proxy forwarded the request" do
    probe = Class.new(Road) { get("/ip") { text client_ip } }
    ip_for = lambda do |peer, forwarded|
      probe.serve("GET", "/ip", "", "x-forwarded-for: #{forwarded}\r\n", "", +"", nil, "HTTP/1.1", peer).split("\r\n\r\n", 2).last
    end
    expect(ip_for.call("192.0.2.2", "203.0.113.7")).to eq("192.0.2.2")
    expect(ip_for.call("2001:db8::5", "203.0.113.7")).to eq("2001:db8::5")
    %w[127.0.0.1 ::1 10.0.0.2 172.17.0.1 192.168.1.1 fd00::1].each do |proxy|
      expect(ip_for.call(proxy, "203.0.113.7")).to(eq("203.0.113.7"), proxy)
    end
    expect(ip_for.call("", "203.0.113.7")).to eq("203.0.113.7")
    # The server hands requests their peer only with request ids on.
    expect(get("/up")["x-request-id"]).not_to be_nil
  end

  # The transfer page submits itself to its own address. One that decodes to another path
  # would let a link change a signed-in person's settings with a same-origin request.
  it "posts the transfer page only to a transfer" do
    cookie = sign_in("eve")
    page = get("/session/transfers/..%2f..%2frooms%2f2%2finvolvement%3finvolvement%3dinvisible", as: cookie)
    expect(page.code).to eq("404")
    expect(page.body.to_s).not_to include("../")
    token = get("/users/me/profile", as: cookie).body[%r{/session/transfers/([^"]+)"}, 1]
    expect(get("/session/transfers/#{token}").body).to include(%(action="/session/transfers/#{token}"))
  end

  # Every message goes to every subscription of everyone who follows the room.
  it "keeps at most twenty push subscriptions for a person" do
    app = SecurityHelpers.push_app
    cookie = raw_post("/session", { email_address: "ada@example.test", password: Server::PASSWORD }, port: app.port)["set-cookie"].split(";").first
    key = OpenSSL::PKey::EC.generate("prime256v1").public_key.to_octet_string(:uncompressed)
    p256dh = [key].pack("m0").tr("+/", "-_").delete("=")
    auth = [OpenSSL::Random.random_bytes(16)].pack("m0").tr("+/", "-_").delete("=")
    25.times do |n|
      fields = { endpoint: "https://fcm.googleapis.com/fcm/send/#{n}", p256dh_key: p256dh, auth_key: auth }
      expect(subscribe(app, cookie, fields).code).to eq("200")
    end
    endpoints = app.db[:push_subscriptions].order(:id).select_map(:endpoint)
    expect(endpoints).to eq((5..24).map { |n| "https://fcm.googleapis.com/fcm/send/#{n}" })
  end
end
