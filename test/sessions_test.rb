require "test_helper"

class SessionsTest < CampfireTest
  # The token changes halfway through these requests, after the user was looked up.
  def test_signing_in_and_out_changes_who_is_signed_in
    person("mia")
    ada = sign_in("ada")
    res = post("/session", {email_address: "mia@example.test", password: Server::PASSWORD}, as: ada)
    mia = res["set-cookie"].split(";").first
    assert_includes get("/users/me/profile", as: mia).body, "mia@example.test"
    assert_equal "302", get("/users/me/profile", as: ada).code

    delete("/session", as: mia)
    assert_equal "302", get("/users/me/profile", as: mia).code
  end

  def test_up_is_public
    assert_includes get("/up").body, "background-color: green"
  end

  def test_signs_in_with_a_digest_from_the_bcrypt_gem
    res = get("/", as: sign_in("ada"))
    assert_equal ["302", "/rooms/1"], [res.code, res["location"]]
  end

  def test_refuses_wrong_credentials
    {"ada@example.test" => "nope", "nobody@example.test" => Server::PASSWORD}.each do |email, password|
      res = post("/session", {email_address: email, password: password})
      assert_equal "401", res.code
      assert_includes res.body, "Wrong email address or password"
    end
  end

  def test_signed_out_requests
    page = get("/rooms/1")
    assert_equal ["302", "/session/new"], [page.code, page["location"]]
    assert_equal "401", post("/rooms/1/messages", {"message[body]" => "hi"}).code
    assert_equal "401", get("/cable").code
  end

  def test_signing_out_ends_the_session_on_the_server
    cookie = sign_in("ada")
    assert_equal "303", delete("/session", as: cookie).code
    assert_equal "/session/new", get("/rooms/1", as: cookie)["location"]
  end

  def test_refuses_cross_site_writes
    cookie = sign_in("ada")
    form = {"message[body]" => "forged"}
    assert_equal "422", post("/rooms/1/messages", form, as: cookie, sec_fetch_site: "cross-site").code
    assert_equal "200", post("/rooms/1/messages", form, as: cookie, sec_fetch_site: "same-origin").code
  end

  def test_refuses_writes_from_another_sites_origin
    cookie = sign_in("ada")
    form = {"message[body]" => "from an old browser"}
    ["https://evil.test", "null", "http://127.0.0.1"].each do |origin|
      assert_equal "422", post("/rooms/1/messages", form, as: cookie, origin: origin).code, origin
    end
    assert_equal "200", post("/rooms/1/messages", form, as: cookie, origin: "http://127.0.0.1:#{Server.port}").code
  end

  def test_returns_to_the_page_asked_for
    asked = get("/rooms/2?from=bookmark")
    assert_equal "/session/new", asked["location"]
    res = post("/session", credentials("ada"), as: asked["set-cookie"].split(";").first)
    assert_equal ["302", "/rooms/2?from=bookmark"], [res.code, res["location"]]
  end

  def test_forgets_an_address_too_long_for_the_cookie
    assert_equal "/session/new", get("/rooms/2?from=#{"a" * 5000}")["location"]
  end

  def test_returns_only_to_this_site
    ["//evil.test/rooms/1", "/\\evil.test/rooms/1", "//rooms/1"].each do |path|
      asked = get(path)
      cookie = asked["set-cookie"].to_s.split(";").first
      assert_equal "/", post("/session", credentials("ada"), as: cookie)["location"], path
    end
  end

  def test_limits_failed_attempts_per_address_across_workers
    assert_equal 2, Server.workers.size
    address = {x_forwarded_for: "203.0.113.7"}
    left = 180 - (Time.now.to_i % 180) # the count starts over every three minutes
    sleep left if left < 10
    wrong = {email_address: "nobody@example.test", password: "guess"}
    codes = Array.new(12) { Thread.new { post("/session", wrong, **address).code } }.map(&:value)
    assert_equal ["401"] * 10 + ["429"] * 2, codes.sort
    refused = post("/session", credentials("ada"), **address)
    assert_equal "429", refused.code
    assert_includes refused.body, "Too many attempts"
    assert_equal "302", post("/session", credentials("ada"), x_forwarded_for: "203.0.113.8").code
  end

  def test_a_successful_sign_in_does_not_count
    address = {x_forwarded_for: "203.0.113.9"}
    12.times { assert_equal "302", post("/session", credentials("eve"), **address).code }
  end

  def test_refuses_writes_from_a_banned_address
    ban = Server.insert(:bans, ip_address: "198.51.100.9", user_id: 2)
    cookie = sign_in("ada")
    banned = {x_forwarded_for: "198.51.100.9"}
    assert_equal "429", post("/rooms/1/messages", {"message[body]" => "hi"}, as: cookie, **banned).code
    assert_equal "429", post("/session", credentials("ada"), **banned).code
    assert_equal "200", get("/rooms/1", as: cookie, **banned).code
    assert_equal "200", post("/rooms/1/messages", {"message[body]" => "hi"}, as: cookie, x_forwarded_for: "198.51.100.10").code
  ensure
    Server.db.execute("DELETE FROM bans WHERE id = ?", [ban])
  end

  def test_marks_the_session_active_at_most_once_an_hour
    cookie = sign_in("ada")
    id = Server.db.execute("SELECT MAX(id) FROM sessions").flatten.first
    recent = (Time.now.utc - 1800).strftime("%Y-%m-%d %H:%M:%S.%6N")
    [[recent, true], [Server::NOW, false]].each do |time, kept|
      Server.db.execute("UPDATE sessions SET last_active_at = ? WHERE id = ?", [time, id])
      get("/rooms/1", as: cookie)
      seen = Server.db.execute("SELECT last_active_at FROM sessions WHERE id = ?", [id]).flatten.first
      assert_equal kept, seen == time, time
    end
  end

  def test_the_cookie_is_not_secure_when_ssl_is_off
    res = post("/session", credentials("ada"))
    refute_match(/secure/i, res["set-cookie"])
  end

  def test_the_session_cookie_has_the_rails_name
    res = post("/session", credentials("ada"))
    assert_equal %w[302 session_token], [res.code, res["set-cookie"][/\A[^=]+/]]
  end

  private

  def credentials(name) = {email_address: "#{name}@example.test", password: Server::PASSWORD}
end
