# frozen_string_literal: true

require "test_helper"

class SessionsTest < CampfireTest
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
end
