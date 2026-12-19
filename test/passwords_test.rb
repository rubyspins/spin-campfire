# frozen_string_literal: true

require "securerandom"
require "test_helper"
%w[vendor/road vendor/spinoff vendor/spin-jobs].each { |dir| $LOAD_PATH.unshift(File.join(Server::ROOT, dir)) }
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/store/users"

# Upstream Campfire's password changes since 90b3300: the current password to change it or the
# email address, and a new password ending every session and sign-in link made before it.
class PasswordsTest < CampfireTest
  def setup
    @name = "pw#{SecureRandom.hex(4)}"
    @id = person(@name)
    @cookie = sign_in(@name)
  end

  def test_the_current_password_is_needed_to_change_the_password_or_email_address
    [{"user[password]" => "a new password"}, {"user[email_address]" => "new-#{@name}@example.test"}].each do |change|
      res = patch("/users/me/profile", change, as: @cookie)
      assert_equal "422", res.code
      assert_includes res.body, "Enter your current password to change your email address or password."
      res = patch("/users/me/profile", change.merge("user[password_challenge]" => "wrong password"), as: @cookie)
      assert_equal "422", res.code
      assert_includes res.body, "That isn&#39;t your current password."
    end
    assert_equal [["#{@name}@example.test", digest]], Server.db.execute("SELECT email_address, password_digest FROM users WHERE id = ?", [@id])

    # The name, the bio and an unchanged email address don't need it.
    form = {"user[name]" => "Renamed", "user[email_address]" => "#{@name}@example.test", "user[bio]" => "Hi"}
    assert_equal "303", patch("/users/me/profile", form, as: @cookie).code
    assert_equal "303", patch("/users/me/profile", {"user[email_address]" => "new-#{@name}@example.test",
      "user[password_challenge]" => Server::PASSWORD}, as: @cookie).code
    assert_equal ["new-#{@name}@example.test"], Server.db.execute("SELECT email_address FROM users WHERE id = ?", [@id]).flatten
  end

  def test_guessing_the_current_password_is_limited_like_signing_in
    address = "203.0.113.#{rand(1..250)}"
    10.times do
      res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => "guess"}, as: @cookie, x_forwarded_for: address)
      assert_equal "422", res.code
    end
    res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD}, as: @cookie, x_forwarded_for: address)
    assert_includes res.body, "Too many attempts"
  end

  def test_a_new_password_ends_sign_in_links_made_before_it
    link = get("/users/me/profile", as: @cookie).body[%r{/session/transfers/([^"]+)"}, 1]
    res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD}, as: @cookie)
    assert_equal "303", res.code
    assert_equal "400", put("/session/transfers/#{link}").code
    fresh = get("/users/me/profile", as: res["set-cookie"].split(";").first).body[%r{/session/transfers/([^"]+)"}, 1]
    assert_equal "303", put("/session/transfers/#{fresh}").code
  end

  # A sign-in checked before a password change, a ban or a deactivation starts no session after it.
  def test_no_session_starts_for_a_password_that_changed_after_it_was_checked
    ENV["DATABASE_PATH"] = Server.db.filename
    checked = digest
    refute_empty Campfire::Store::Users.start_session(@id, "127.0.0.1", "test", checked)
    Server.db.execute("UPDATE users SET password_digest = 'changed' WHERE id = ?", [@id])
    assert_empty Campfire::Store::Users.start_session(@id, "127.0.0.1", "test", checked)
    Server.db.execute("UPDATE users SET password_digest = ?, status = 1 WHERE id = ?", [checked, @id])
    assert_empty Campfire::Store::Users.start_session(@id, "127.0.0.1", "test", checked)
  ensure
    Campfire::Store.close
  end

  private

  def digest = Server.db.execute("SELECT password_digest FROM users WHERE id = ?", [@id]).flatten.first
end
