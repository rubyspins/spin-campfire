require "spec_helper"

module SessionsHelpers
  def credentials(name) = {email_address: "#{name}@example.test", password: Server::PASSWORD}
end

include SessionsHelpers

describe "Sessions" do
  # The token changes halfway through these requests, after the user was looked up.
  it "signing in and out changes who is signed in" do
    person("mia")
    ada = sign_in("ada")
    res = post("/session", {email_address: "mia@example.test", password: Server::PASSWORD}, as: ada)
    mia = res["set-cookie"].split(";").first
    expect(get("/users/me/profile", as: mia).body).to include("mia@example.test")
    expect(get("/users/me/profile", as: ada).code).to eq("302")

    delete("/session", as: mia)
    expect(get("/users/me/profile", as: mia).code).to eq("302")
  end

  it "up is public" do
    expect(get("/up").body).to include("background-color: green")
  end

  it "signs in with a digest from the bcrypt gem" do
    res = get("/", as: sign_in("ada"))
    expect([res.code, res["location"]]).to eq(["302", "/rooms/1"])
  end

  it "refuses wrong credentials" do
    {"ada@example.test" => "nope", "nobody@example.test" => Server::PASSWORD}.each do |email, password|
      res = post("/session", {email_address: email, password: password})
      expect(res.code).to eq("401")
      expect(res.body).to include("Wrong email address or password")
    end
  end

  it "signed out requests" do
    page = get("/rooms/1")
    expect([page.code, page["location"]]).to eq(["302", "/session/new"])
    expect(post("/rooms/1/messages", {"message[body]" => "hi"}).code).to eq("401")
    expect(get("/cable").code).to eq("401")
  end

  it "signing out ends the session on the server" do
    cookie = sign_in("ada")
    expect(delete("/session", as: cookie).code).to eq("303")
    expect(get("/rooms/1", as: cookie)["location"]).to eq("/session/new")
  end

  it "refuses cross site writes" do
    cookie = sign_in("ada")
    form = {"message[body]" => "forged"}
    expect(post("/rooms/1/messages", form, as: cookie, sec_fetch_site: "cross-site").code).to eq("422")
    expect(post("/rooms/1/messages", form, as: cookie, sec_fetch_site: "same-origin").code).to eq("200")
  end

  it "refuses writes from another sites origin" do
    cookie = sign_in("ada")
    form = {"message[body]" => "from an old browser"}
    ["https://evil.test", "null", "http://127.0.0.1"].each do |origin|
      expect(post("/rooms/1/messages", form, as: cookie, origin: origin).code).to(eq("422"), origin)
    end
    expect(post("/rooms/1/messages", form, as: cookie, origin: "http://127.0.0.1:#{Server.port}").code).to eq("200")
  end

  it "returns to the page asked for" do
    asked = get("/rooms/2?from=bookmark")
    expect(asked["location"]).to eq("/session/new")
    res = post("/session", credentials("ada"), as: asked["set-cookie"].split(";").first)
    expect([res.code, res["location"]]).to eq(["302", "/rooms/2?from=bookmark"])
  end

  it "forgets an address too long for the cookie" do
    expect(get("/rooms/2?from=#{"a" * 5000}")["location"]).to eq("/session/new")
  end

  it "returns only to this site" do
    ["//evil.test/rooms/1", "/\\evil.test/rooms/1", "//rooms/1"].each do |path|
      asked = get(path)
      cookie = asked["set-cookie"].to_s.split(";").first
      expect(post("/session", credentials("ada"), as: cookie)["location"]).to(eq("/"), path)
    end
  end

  it "limits failed attempts per address across workers" do
    expect(Server.workers.size).to eq(2)
    address = {x_forwarded_for: "203.0.113.7"}
    left = 180 - (Time.now.to_i % 180) # the count starts over every three minutes
    sleep left if left < 10
    wrong = {email_address: "nobody@example.test", password: "guess"}
    codes = Array.new(12) { Thread.new { post("/session", wrong, **address).code } }.map(&:value)
    expect(codes.sort).to eq(["401"] * 10 + ["429"] * 2)
    refused = post("/session", credentials("ada"), **address)
    expect(refused.code).to eq("429")
    expect(refused.body).to include("Too many attempts")
    expect(post("/session", credentials("ada"), x_forwarded_for: "203.0.113.8").code).to eq("302")
  end

  it "a successful sign in does not count" do
    address = {x_forwarded_for: "203.0.113.9"}
    12.times { expect(post("/session", credentials("eve"), **address).code).to eq("302") }
  end

  it "refuses writes from a banned address" do
    ban = Server.insert(:bans, ip_address: "198.51.100.9", user_id: 2)
    cookie = sign_in("ada")
    banned = {x_forwarded_for: "198.51.100.9"}
    expect(post("/rooms/1/messages", {"message[body]" => "hi"}, as: cookie, **banned).code).to eq("429")
    expect(post("/session", credentials("ada"), **banned).code).to eq("429")
    expect(get("/rooms/1", as: cookie, **banned).code).to eq("200")
    expect(post("/rooms/1/messages", {"message[body]" => "hi"}, as: cookie, x_forwarded_for: "198.51.100.10").code).to eq("200")
  ensure
    Server.db.execute("DELETE FROM bans WHERE id = ?", [ban])
  end

  it "marks the session active at most once an hour" do
    cookie = sign_in("ada")
    id = Server.db.execute("SELECT MAX(id) FROM sessions").flatten.first
    recent = (Time.now.utc - 1800).strftime("%Y-%m-%d %H:%M:%S.%6N")
    [[recent, true], [Server::NOW, false]].each do |time, kept|
      Server.db.execute("UPDATE sessions SET last_active_at = ? WHERE id = ?", [time, id])
      get("/rooms/1", as: cookie)
      seen = Server.db.execute("SELECT last_active_at FROM sessions WHERE id = ?", [id]).flatten.first
      expect(seen == time).to(eq(kept), time)
    end
  end

  it "the cookie is not secure when ssl is off" do
    res = post("/session", credentials("ada"))
    expect(res["set-cookie"]).not_to match(/secure/i)
  end

  it "the session cookie has the rails name" do
    res = post("/session", credentials("ada"))
    expect([res.code, res["set-cookie"][/\A[^=]+/]]).to eq(%w[302 session_token])
  end
end
