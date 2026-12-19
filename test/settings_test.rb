# frozen_string_literal: true

require "rqrcode"
require "securerandom"
require "vips"
require "test_helper"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/tokens"

class SettingsTest < CampfireTest
  def setup
    @admin_id = person("chief#{SecureRandom.hex(4)}", role: 1)
    @admin = sign_in_id(@admin_id)
    @member_id = person("member#{SecureRandom.hex(4)}")
    @member = sign_in_id(@member_id)
  end

  def test_profile_pages_for_an_administrator_and_a_member
    [@admin, @member].each do |cookie|
      page = get("/users/me/profile", as: cookie)
      assert_equal "200", page.code
      assert_includes page.body, %(action="/users/me/profile")
      assert_includes page.body, "/session/transfers/"
    end
    other = get("/users/#{@member_id}", as: @admin).body
    assert_includes other, "/users/#{@member_id}/ban"
    assert_includes other, "mailto:"
    seen = get("/users/#{@admin_id}", as: @member)
    assert_equal "200", seen.code
    refute_includes seen.body, "/ban"
    refute_includes seen.body, "mailto:"
    assert_includes get("/users/#{@member_id}", as: @member).body, %(href="/users/me/profile")
    assert_equal "404", get("/users/999999", as: @member).code
    assert_equal "/session/new", get("/users/me/profile")["location"]
  end

  def test_updates_a_profile_field_by_field
    email = "renamed#{SecureRandom.hex(4)}@example.test"
    res = patch("/users/me/profile", {"user[name]" => " Grace ", "user[email_address]" => email, "user[bio]" => "Ships", "user[password]" => "",
      "user[password_challenge]" => Server::PASSWORD}, as: @member)
    assert_equal ["303", "/users/me/profile"], [res.code, res["location"]]
    assert_equal [["Grace", email, "Ships"]], Server.db.execute("SELECT name, email_address, bio FROM users WHERE id = ?", [@member_id])

    assert_equal "303", put("/users/me/profile", {"user[bio]" => "Only this"}, as: @member).code
    assert_equal [["Grace", "Only this"]], Server.db.execute("SELECT name, bio FROM users WHERE id = ?", [@member_id])

    {"user[name]" => " ", "user[email_address]" => "nobody", "user[bio]" => "x" * 201, "user[password]" => "p" * 73}.each do |field, value|
      res = patch("/users/me/profile", {field => value}, as: @member)
      assert_equal "422", res.code, field
      assert_includes res.body, "flash", field
    end
    assert_equal "422", patch("/users/me/profile", {"user[email_address]" => "ada@example.test"}, as: @member).code
    assert_equal [["Grace", email]], Server.db.execute("SELECT name, email_address FROM users WHERE id = ?", [@member_id])
  end

  def test_changing_the_password_ends_every_session_and_starts_one_for_this_browser
    other = sign_in_id(@member_id)
    res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD}, as: @member)
    assert_equal "303", res.code
    renewed = res["set-cookie"].split(";").first
    assert_equal "200", get("/users/me/profile", as: renewed).code
    [@member, other].each { |cookie| assert_equal "/session/new", get("/users/me/profile", as: cookie)["location"] }
    email = Server.db.execute("SELECT email_address FROM users WHERE id = ?", [@member_id]).flatten.first
    assert_equal "401", post("/session", {email_address: email, password: Server::PASSWORD}).code
    assert_equal "302", post("/session", {email_address: email, password: "a new password"}).code
  end

  def test_avatar_upload_and_removal
    png = Vips::Image.black(64, 64).add(90).cast(:uchar).write_to_buffer(".png").b
    res = multipart("/users/me/profile", {"_method" => "patch"}, "user[avatar]", "me.png", png, as: @member)
    assert_equal "303", res.code
    assert_equal 1, avatars(@member_id)
    assert_includes get("/users/me/profile", as: @member).body, %(action="/users/me/avatar")
    assert_equal "303", delete("/users/me/avatar", as: @member).code
    assert_equal 0, avatars(@member_id)
  end

  def test_account_page_for_an_administrator_and_a_member
    admin_page = get("/account/edit", as: @admin)
    assert_equal "200", admin_page.code
    assert_includes admin_page.body, %(name="account[name]")
    assert_includes admin_page.body, %(action="/account/users/#{@member_id}")
    assert_includes admin_page.body, %(href="/account/bots")
    member_page = get("/account/edit", as: @member)
    assert_equal "200", member_page.code
    refute_includes member_page.body, %(name="account[name]")
    refute_includes member_page.body, "/account/users/"
    assert_includes member_page.body, "/join/#{Server::JOIN_CODE}"
    assert_equal "/account/edit", get("/account", as: @member)["location"]

    {"/account/custom_styles/edit" => :get, "/account" => :patch, "/account/join_code" => :post, "/account/logo" => :delete,
     "/account/users/#{@admin_id}" => :delete, "/account/custom_styles" => :patch}.each do |path, method|
      assert_equal "403", send(method, path, as: @member).code, "#{method} #{path}"
    end
    assert_equal "403", patch("/account/users/#{@admin_id}", {"user[role]" => "member"}, as: @member).code
    assert_equal "403", delete("/account/logo").code
    assert_equal "200", get("/account/custom_styles/edit", as: @admin).code
  end

  def test_next_page_of_members
    res = get("/account/users?page=1&format=turbo_stream", as: @admin)
    assert_equal "200", res.code
    assert_includes res["content-type"], "turbo-stream"
    assert_includes res.body, %(target="next_page_container")
  end

  def test_roles_and_deactivation
    assert_equal "303", patch("/account/users/#{@member_id}", {"user[role]" => "administrator"}, as: @admin).code
    assert_equal [1], role(@member_id)
    assert_equal "303", put("/account/users/#{@member_id}", {"user[role]" => "member"}, as: @admin).code
    assert_equal [0], role(@member_id)
    assert_equal "422", patch("/account/users/#{@member_id}", {"user[role]" => "owner"}, as: @admin).code

    Server.insert(:memberships, room_id: LOBBY, user_id: @member_id)
    direct = Server.insert(:rooms, name: nil, type: "Rooms::Direct", creator_id: @member_id)
    Server.insert(:memberships, room_id: direct, user_id: @member_id)
    assert_equal "303", delete("/account/users/#{@member_id}", as: @admin).code
    status, email = Server.db.execute("SELECT status, email_address FROM users WHERE id = ?", [@member_id]).first
    assert_equal 1, status
    assert_includes email, "-deactivated-"
    assert_equal [direct], Server.db.execute("SELECT room_id FROM memberships WHERE user_id = ?", [@member_id]).flatten
    assert_equal "/session/new", get("/", as: @member)["location"]
    refute_includes get("/account/edit", as: @admin).body, "/account/users/#{@member_id}"
  end

  def test_ban_and_unban
    # Its own range: sessions_test uses 203.0.113.x for addresses it pushes over the sign-in limit.
    address = "192.0.2.#{rand(1..250)}"
    rogue_id = person("rogue#{SecureRandom.hex(4)}")
    Server.insert(:memberships, room_id: LOBBY, user_id: rogue_id)
    rogue = sign_in_id(rogue_id, x_forwarded_for: address)
    sign_in_id(rogue_id, x_forwarded_for: "10.1.2.3")
    message = say(LOBBY, "<p>spam</p>", as: rogue)
    Server.insert(:memberships, room_id: LOBBY, user_id: @admin_id)
    kept = say(LOBBY, "<p>fine</p>", as: @admin)

    assert_equal "403", post("/users/#{rogue_id}/ban", as: @member).code
    assert_equal "422", post("/users/#{@admin_id}/ban", as: @admin).code
    res = post("/users/#{rogue_id}/ban", as: @admin)
    assert_equal ["303", "/users/#{rogue_id}"], [res.code, res["location"]]

    assert_equal [2], Server.db.execute("SELECT status FROM users WHERE id = ?", [rogue_id]).flatten
    assert_equal [address], Server.db.execute("SELECT ip_address FROM bans WHERE user_id = ?", [rogue_id]).flatten
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM sessions WHERE user_id = ?", [rogue_id]).flatten
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM messages WHERE creator_id = ?", [rogue_id]).flatten
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM messages WHERE id = ?", [message]).flatten
    assert_equal [1], Server.db.execute("SELECT COUNT(*) FROM messages WHERE id = ?", [kept]).flatten
    assert_equal "/session/new", get("/", as: rogue)["location"]
    email = Server.db.execute("SELECT email_address FROM users WHERE id = ?", [rogue_id]).flatten.first
    assert_equal "429", post("/session", {email_address: email, password: Server::PASSWORD}, x_forwarded_for: address).code
    assert_equal "401", post("/session", {email_address: email, password: Server::PASSWORD}, x_forwarded_for: "198.18.0.1").code
    assert_includes get("/account/edit", as: @admin).body, "banned"
    refute_includes get("/account/edit", as: @member).body, Server.db.execute("SELECT name FROM users WHERE id = ?", [rogue_id]).flatten.first
    assert_includes get("/users/#{rogue_id}", as: @admin).body, "Remove ban"

    assert_equal "403", delete("/users/#{rogue_id}/ban", as: @member).code
    assert_equal "303", delete("/users/#{rogue_id}/ban", as: @admin).code
    assert_equal [0], Server.db.execute("SELECT status FROM users WHERE id = ?", [rogue_id]).flatten
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM bans WHERE user_id = ?", [rogue_id]).flatten
    assert_equal "302", post("/session", {email_address: email, password: Server::PASSWORD}, x_forwarded_for: address).code
  end

  def test_session_transfer
    link = get("/users/me/profile", as: @member).body[%r{/session/transfers/([^"]+)"}, 1]
    page = get("/session/transfers/#{link}")
    assert_equal "200", page.code
    assert_includes page.body, %(action="/session/transfers/#{link}")

    res = put("/session/transfers/#{link}")
    assert_equal ["303", "/"], [res.code, res["location"]]
    cookie = res["set-cookie"].split(";").first
    assert_includes get("/users/me/profile", as: cookie).body, Server.db.execute("SELECT name FROM users WHERE id = ?", [@member_id]).flatten.first

    expired = Campfire::Tokens.generate(@member_id.to_s, "transfer", Time.now.to_i - 1)
    avatar = Campfire::Tokens.generate(@member_id.to_s, "avatar")
    [expired, avatar, "#{link}x", "nonsense"].each do |token|
      res = put("/session/transfers/#{token}")
      assert_equal "400", res.code, token
      assert_nil res["set-cookie"]
    end

    bot = Server.insert(:users, name: "Transfer bot", role: 2, bot_token: SecureRandom.hex(6))
    assert_equal "400", put("/session/transfers/#{Campfire::Tokens.generate(bot.to_s, "transfer", Time.now.to_i + 60)}").code
    Server.db.execute("UPDATE users SET status = 1 WHERE id = ?", [@member_id])
    assert_equal "400", put("/session/transfers/#{link}").code
  end

  def test_qr_code
    url = "http://campfire.test/session/transfers/abc--123"
    res = get("/qr_code/#{[url].pack("m0").tr("+/", "-_")}", as: @member)
    assert_equal "200", res.code
    assert_equal "image/svg+xml", res["content-type"]
    assert_equal RQRCode::QRCode.new(url).as_svg(viewbox: true, fill: :white, color: :black), res.body
    assert_equal "400", get("/qr_code/%25%25%25", as: @member).code
    assert_equal "400", get("/qr_code/#{["x" * 5000].pack("m0").tr("+/", "-_")}", as: @member).code
    assert_equal "/session/new", get("/qr_code/#{[url].pack("m0").tr("+/", "-_")}")["location"]
  end

  def test_custom_styles_cannot_close_the_style_element
    css = "body { color: red } </style><script>alert(1)</script>"
    original = Server.db.execute("SELECT custom_styles FROM accounts").flatten.first
    res = patch("/account/custom_styles", {"account[custom_styles]" => css}, as: @admin)
    assert_equal ["303", "/account/custom_styles/edit"], [res.code, res["location"]]
    page = get("/users/me/profile", as: @member).body
    assert_includes page, "body { color: red } <\\/style><script>alert(1)</script></style>"
    refute_includes page, "</style><script>alert(1)"
    sheet = get("/account/custom_styles.css", as: @member)
    assert_equal ["200", "text/css; charset=utf-8", css], [sheet.code, sheet["content-type"], sheet.body]
    assert_includes get("/account/custom_styles/edit", as: @admin).body, "&lt;/style&gt;&lt;script&gt;"
    assert_equal "422", patch("/account/custom_styles", {"account[custom_styles]" => "a" * 100_001}, as: @admin).code
  ensure
    Server.db.execute("UPDATE accounts SET custom_styles = ?", [original])
  end

  # On a server of its own: the account's name, join code and settings, and its only administrator.
  def test_account_settings_and_the_last_administrator
    app = Server::Fresh.new("DISABLE_SSL" => "true")
    app.start
    on(app) do
      owner = post("/first_run", {"user[name]" => "Owner", "user[email_address]" => "owner@example.test", "user[password]" => Server::PASSWORD})["set-cookie"].split(";").first
      code = app.db.execute("SELECT join_code FROM accounts").flatten.first
      joined = post("/join/#{code}", {"user[name]" => "Joe", "user[email_address]" => "joe@example.test", "user[password]" => Server::PASSWORD})
      joe = joined["set-cookie"].split(";").first
      joe_id = app.db.execute("SELECT id FROM users WHERE name = 'Joe'").flatten.first

      assert_equal "303", patch("/account", {"account[name]" => " Dojo "}, as: owner).code
      assert_equal "422", patch("/account", {"account[name]" => ""}, as: owner).code
      assert_equal ["Dojo"], app.db.execute("SELECT name FROM accounts").flatten
      assert_equal "303", put("/account", {"account[settings][restrict_room_creation_to_administrators]" => "true"}, as: owner).code
      assert_equal [{"restrict_room_creation_to_administrators" => true}], app.db.execute("SELECT settings FROM accounts").flatten.map { |s| JSON.parse(s) }
      assert_equal "403", get("/rooms/opens/new", as: joe).code
      assert_equal "303", put("/account", {"account[settings][restrict_room_creation_to_administrators]" => "false"}, as: owner).code
      assert_equal "200", get("/rooms/opens/new", as: joe).code

      assert_equal "303", post("/account/join_code", as: owner).code
      fresh_code = app.db.execute("SELECT join_code FROM accounts").flatten.first
      refute_equal code, fresh_code
      assert_equal "404", get("/join/#{code}").code
      assert_equal "200", get("/join/#{fresh_code}").code

      logo = Vips::Image.black(120, 80).add(40).cast(:uchar).write_to_buffer(".png").b
      assert_equal "303", multipart("/account", {"_method" => "patch"}, "account[logo]", "logo.png", logo, as: owner).code
      assert_equal [1], app.db.execute("SELECT COUNT(*) FROM active_storage_attachments WHERE record_type = 'Account' AND name = 'logo'").flatten
      assert_includes get("/account/edit", as: owner).body, "Delete logo"
      assert_equal "303", delete("/account/logo?v=1", as: owner).code
      assert_equal [0], app.db.execute("SELECT COUNT(*) FROM active_storage_attachments WHERE record_type = 'Account'").flatten

      # The only administrator can be neither demoted, removed nor banned, even by a second one later.
      assert_equal "422", patch("/account/users/1", {"user[role]" => "member"}, as: owner).code
      assert_equal "422", delete("/account/users/1", as: owner).code
      assert_equal "303", patch("/account/users/#{joe_id}", {"user[role]" => "administrator"}, as: owner).code
      assert_equal "303", patch("/account/users/1", {"user[role]" => "member"}, as: joe).code
      assert_equal "422", patch("/account/users/#{joe_id}", {"user[role]" => "member"}, as: joe).code
      assert_equal "422", delete("/account/users/#{joe_id}", as: joe).code
      assert_equal "403", delete("/account/users/#{joe_id}", as: owner).code
      assert_equal "403", post("/users/#{joe_id}/ban", as: owner).code
      assert_equal [[1, 0], [2, 1]], app.db.execute("SELECT id, role FROM users ORDER BY id")
    end
  ensure
    app&.stop
  end

  private

  def sign_in_id(id, **headers)
    email = Server.db.execute("SELECT email_address FROM users WHERE id = ?", [id]).flatten.first
    res = post("/session", {email_address: email, password: Server::PASSWORD}, **headers)
    assert_equal "302", res.code
    res["set-cookie"].split(";").first
  end

  def role(id) = Server.db.execute("SELECT role FROM users WHERE id = ?", [id]).flatten
  def avatars(id) = Server.db.execute("SELECT COUNT(*) FROM active_storage_attachments WHERE record_type = 'User' AND record_id = ? AND name = 'avatar'", [id]).flatten.first

  def multipart(path, fields, name, filename, data, as:)
    boundary = "----SettingsTest#{SecureRandom.hex(8)}"
    body = +"".b
    fields.each { |key, value| body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{key}\"\r\n\r\n#{value}\r\n".b }
    body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{name}\"; filename=\"#{filename}\"\r\nContent-Type: image/png\r\n\r\n".b
    body << data << "\r\n--#{boundary}--\r\n".b
    req = Net::HTTP::Post.new(path)
    req["cookie"] = as
    req["content-type"] = "multipart/form-data; boundary=#{boundary}"
    req.body = body
    res = Net::HTTP.start("127.0.0.1", @app ? @app.port : Server.port) { |http| http.request(req) }
    refute_equal "500", res.code
    res
  end

  def on(app)
    @app = app
    yield
  ensure
    @app = nil
  end

  def request(method, path, as: nil, form: nil, headers: {})
    return super if @app.nil?
    req = Net::HTTP.const_get(method).new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    req.set_form_data(form) if form
    res = Net::HTTP.start("127.0.0.1", @app.port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    refute_equal "500", res.code, "#{method} #{path}\n#{@app.log.lines.last(5).join}"
    res
  end
end
