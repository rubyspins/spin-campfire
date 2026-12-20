require "rqrcode"
require_relative "../app"
require_relative "../tokens"
require_relative "../cable/live"
require_relative "../store/settings"
require_relative "accounts"
require_relative "messages"
require_relative "sessions"

module Campfire
  module UserHelpers
    MAX_BIO = 200
    MAX_QR_VALUE = 4096

    def qr_text(value)
      return "" if value.bytesize > MAX_QR_VALUE

      padded = value.tr("-_", "+/").delete("=")
      padded += "=" * ((4 - (padded.length % 4)) % 4)
      text = padded.unpack1("m0").to_s.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text : ""
    rescue ArgumentError
      ""
    end

    # The signed-in administrator. 403 for anyone else.
    def administrator!
      user = Store::Users.find(current_user_id)
      halt 403, "" if user.nil? || !user.administrator?

      user
    end

    def show_profile(page)
      user = page.user
      user.avatar_attached = Store::Settings.avatar?(user.id)
      page.title = user.name
      page.nav = Views.users_profiles_show_nav(page: page)
      show page, Views.users_profiles_show(page: page, shared: Store::Settings.rooms(user.id, false), directs: Store::Settings.rooms(user.id, true))
    end

    # Each of the profile's forms sends only its own fields. Only those change.
    def update_profile
      user_id = current_user_id
      values = form
      changes = profile_changes(values, user_id)
      password = checked_password(values["user[password]"].to_s)
      checked = challenge?(password, changes, user_id) ? password_challenge(user_id, values["user[password_challenge]"].to_s) : ""
      digest = password.empty? ? "" : Store::Users.digest(password)
      save_avatar user_id
      token = Store::Settings.update_profile(user_id, changes, digest, checked, client_ip, header("user-agent").to_s)
      profile_refused CHALLENGE_WRONG if token.nil?

      password_changed(user_id, token) unless digest.empty?
      redirect "/users/me/profile", 303
    end

    # This session carries the new token; every other one has ended.
    def password_changed(user_id, token)
      session["token"] = token
      Cable::Live.password_changed(user_id)
    end

    # The fields the form sent, each checked.
    def profile_changes(values, user_id)
      changes = {}
      changes["name"] = checked_name if values.key?("user[name]")
      changes["email_address"] = checked_email(user_id) if values.key?("user[email_address]")
      changes["bio"] = checked_bio(values["user[bio]"].to_s) if values.key?("user[bio]")
      changes
    end

    def checked_name
      name = person_name
      profile_refused "Enter a name of up to 100 characters." unless name.valid_encoding? && !name.empty? && name.length <= 100

      name
    end

    def checked_email(user_id)
      email = person_email
      profile_refused "Enter a valid email address." unless email.valid_encoding? && email.match?(/\A[^\s@]+@[^\s@]+\z/)
      profile_refused "Someone else has that email address." if Store::Settings.email_taken?(email, user_id)

      email
    end

    def checked_bio(text)
      bio = stripped(text)
      profile_refused "Keep the bio under #{MAX_BIO} characters." unless bio.valid_encoding? && bio.length <= MAX_BIO

      bio
    end

    def checked_password(password)
      profile_refused "Use a password of up to 72 bytes." unless password.valid_encoding? && password.bytesize <= 72

      password
    end

    # A new password, or a new email address, needs the current password.
    def challenge?(password, changes, user_id)
      return true unless password.empty?

      changes.key?("email_address") && changes["email_address"] != Store::Settings.email(user_id)
    end

    CHALLENGE_MISSING = "Enter your current password to change your email address or password."
    CHALLENGE_WRONG = "That isn't your current password."

    # The digest the current password matched. Changing the password or the email address needs
    # it, since a password reset goes to that address. Limited like signing in, so the password
    # can't be guessed here instead.
    def password_challenge(user_id, challenge)
      profile_refused CHALLENGE_MISSING if challenge.empty?

      address = "profile #{client_ip}"
      profile_refused "Too many attempts. Try again in a few minutes." if Store::Users.too_many_attempts?(address)

      digest = Store::Settings.password_digest(user_id)
      profile_refused CHALLENGE_WRONG unless challenge.valid_encoding? && Store::Users.password?(digest, challenge)

      Store::Users.forget_attempt(address)
      digest
    end

    def profile_refused(alert)
      status 422
      page = new_page("My profile")
      page.alert = alert
      show_profile page
      halt
    end
  end

  class App < Road
    extend UserHelpers

    get("/users/me/profile") { show_profile(new_page("My profile")) }
    patch("/users/me/profile", max_body: MAX_AVATAR_BODY) { update_profile }
    put("/users/me/profile", max_body: MAX_AVATAR_BODY) { update_profile }

    delete "/users/me/avatar" do
      user_id = current_user_id
      Store::Settings.remove_attachment("User", user_id, "avatar")
      Store::Settings.touch_user(user_id)
      redirect "/users/me/profile", 303
    end

    get "/users/:id(int)" do |id|
      person = Store::Users.find(id)
      not_found! if person.nil?
      page = new_page(person.name)
      page.nav = Views.users_show_nav(page: page, user: person)
      show page, Views.users_show(page: page, user: person)
    end

    # Signs them out, blocks their addresses and removes their messages.
    post "/users/:id(int)/ban" do |id|
      administrator = administrator!
      not_found! if Store::Users.find(id).nil?
      halt 422, {error: "self"} if id == administrator.id

      recent = Store::Settings.recent_messages(id)
      halt 422, {error: "last_administrator"} unless Store::Settings.ban(id)

      Cable::Live.sessions_ended(id)
      recent.each { |row| announce(row["room_id"].to_i, "delete", row["id"].to_i) }
      redirect "/users/#{id}", 303
    end

    delete "/users/:id(int)/ban" do |id|
      administrator!
      not_found! if Store::Users.find(id).nil?
      Store::Settings.unban(id)
      redirect "/users/#{id}", 303
    end

    # The link from a profile, opened on another device. The page sends it back as a PUT,
    # so a link preview that only fetches it signs nobody in.
    # The page posts itself back to the address it was opened at, so a token that decodes to
    # "../" or "?" would send a signed-in person's browser to any other route.
    get "/session/transfers/:token" do |token|
      not_found! unless token.bytesize <= 4096 && token.match?(/\A[A-Za-z0-9_-]+\z/)
      page = new_page("Campfire")
      page.head = %(<meta name="turbo-visit-control" content="reload">)
      show page, Views.sessions_transfers_show(token: token)
    end

    put "/session/transfers/:token" do |token|
      value = Tokens.verify(token, "transfer")
      dot = value.index(".")
      user_id = dot.nil? ? 0 : Store::Settings.transferable(value[0, dot].to_i, value[dot + 1, value.length].to_s)
      halt 400, {error: "invalid_transfer"} if user_id.zero?

      start_session user_id
      redirect "/", 303
    end

    # value is the text, in URL-safe Base64.
    get "/qr_code/:value" do |value|
      text = qr_text(value)
      halt 400, {error: "invalid"} if text.empty?

      svg = ""
      begin
        svg = RQRCode::QRCode.new(text).as_svg(viewbox: true, fill: :white, color: :black)
      rescue RQRCodeCore::QRCodeRunTimeError
        halt 400, {error: "too_long"}
      end
      set_header "cache-control", "public, max-age=31536000, immutable"
      content_type "image/svg+xml"
      res.body = svg
      nil
    end
  end
end
