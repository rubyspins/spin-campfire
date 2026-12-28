require "securerandom"
require "spec_helper"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/store/users"

# Upstream Campfire's password changes since 90b3300: the current password to change it or the
# email address, and a new password ending every session and sign-in link made before it.
module PasswordsHelpers
  def digest = Server.db[:users].where(id: person_id).get(:password_digest)
end

include PasswordsHelpers

describe "Passwords" do
  let(:login) { "pw#{SecureRandom.hex(4)}" }
  let!(:person_id) { person(login) }
  let!(:cookie) { sign_in(login) }

  it "asks for the current password to change the password or email address" do
    [{ "user[password]" => "a new password" }, { "user[email_address]" => "new-#{login}@example.test" }].each do |change|
      res = patch("/users/me/profile", change, as: cookie)
      expect(res.code).to eq("422")
      expect(res.body).to include("Enter your current password to change your email address or password.")
      res = patch("/users/me/profile", change.merge("user[password_challenge]" => "wrong password"), as: cookie)
      expect(res.code).to eq("422")
      expect(res.body).to include("That isn&#39;t your current password.")
    end
    expect(Server.db[:users].where(id: person_id).select_rows(:email_address, :password_digest)).to eq([["#{login}@example.test", digest]])

    # The name, the bio and an unchanged email address don't need it.
    form = { "user[name]" => "Renamed", "user[email_address]" => "#{login}@example.test", "user[bio]" => "Hi" }
    expect(patch("/users/me/profile", form, as: cookie).code).to eq("303")
    expect(patch("/users/me/profile", { "user[email_address]" => "new-#{login}@example.test",
      "user[password_challenge]" => Server::PASSWORD }, as: cookie).code).to eq("303")
    expect(Server.db[:users].where(id: person_id).select_map(:email_address)).to eq(["new-#{login}@example.test"])
  end

  it "limits guesses at the current password as it limits signing in" do
    address = "203.0.113.#{rand(1..250)}"
    10.times do
      res = patch("/users/me/profile", { "user[password]" => "a new password", "user[password_challenge]" => "guess" }, as: cookie, x_forwarded_for: address)
      expect(res.code).to eq("422")
    end
    res = patch("/users/me/profile", { "user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD }, as: cookie, x_forwarded_for: address)
    expect(res.body).to include("Too many attempts")
  end

  it "ends sign-in links made before a new password" do
    link = get("/users/me/profile", as: cookie).body[%r{/session/transfers/([^"]+)"}, 1]
    res = patch("/users/me/profile", { "user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD }, as: cookie)
    expect(res.code).to eq("303")
    expect(put("/session/transfers/#{link}").code).to eq("400")
    fresh = get("/users/me/profile", as: res["set-cookie"].split(";").first).body[%r{/session/transfers/([^"]+)"}, 1]
    expect(put("/session/transfers/#{fresh}").code).to eq("303")
  end

  # A sign-in checked before a password change, a ban or a deactivation starts no session after it.
  it "starts no session for a password that changed after it was checked" do
    ENV["DATABASE_PATH"] = Server.db_path
    checked = digest
    expect(Campfire::Store::Users.start_session(person_id, "127.0.0.1", "test", checked)).not_to be_empty
    Server.db[:users].where(id: person_id).update(password_digest: "changed")
    expect(Campfire::Store::Users.start_session(person_id, "127.0.0.1", "test", checked)).to be_empty
    Server.db[:users].where(id: person_id).update(password_digest: checked, status: 1)
    expect(Campfire::Store::Users.start_session(person_id, "127.0.0.1", "test", checked)).to be_empty
  ensure
    Campfire::Store.close
  end
end
