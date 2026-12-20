require "rqrcode"
require "securerandom"
require "vips"
require "spec_helper"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/tokens"

module SettingsHelpers
  def sign_in_id(id, **headers)
    email = Server.db.execute("SELECT email_address FROM users WHERE id = ?", [id]).flatten.first
    res = post("/session", {email_address: email, password: Server::PASSWORD}, **headers)
    expect(res.code).to eq("302")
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
    expect(res.code).not_to eq("500")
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
    expect(res.code).not_to(eq("500"), "#{method} #{path}\n#{@app.log.lines.last(5).join}")
    res
  end
end

include SettingsHelpers

describe "Settings" do
  let!(:admin_id) { person("chief#{SecureRandom.hex(4)}", role: 1) }
  let!(:admin) { sign_in_id(admin_id) }
  let!(:member_id) { person("member#{SecureRandom.hex(4)}") }
  let!(:member) { sign_in_id(member_id) }

  context "profiles" do
    it "show an administrator more than a member" do
      [admin, member].each do |cookie|
        page = get("/users/me/profile", as: cookie)
        expect(page.code).to eq("200")
        expect(page.body).to include(%(action="/users/me/profile"))
        expect(page.body).to include("/session/transfers/")
      end
      other = get("/users/#{member_id}", as: admin).body
      expect(other).to include("/users/#{member_id}/ban")
      expect(other).to include("mailto:")
      seen = get("/users/#{admin_id}", as: member)
      expect(seen.code).to eq("200")
      expect(seen.body).not_to include("/ban")
      expect(seen.body).not_to include("mailto:")
      expect(get("/users/#{member_id}", as: member).body).to include(%(href="/users/me/profile"))
      expect(get("/users/999999", as: member).code).to eq("404")
      expect(get("/users/me/profile")["location"]).to eq("/session/new")
    end

    it "save field by field" do
      email = "renamed#{SecureRandom.hex(4)}@example.test"
      res = patch("/users/me/profile", {"user[name]" => " Grace ", "user[email_address]" => email, "user[bio]" => "Ships", "user[password]" => "",
        "user[password_challenge]" => Server::PASSWORD}, as: member)
      expect([res.code, res["location"]]).to eq(["303", "/users/me/profile"])
      expect(Server.db.execute("SELECT name, email_address, bio FROM users WHERE id = ?", [member_id])).to eq([["Grace", email, "Ships"]])

      expect(put("/users/me/profile", {"user[bio]" => "Only this"}, as: member).code).to eq("303")
      expect(Server.db.execute("SELECT name, bio FROM users WHERE id = ?", [member_id])).to eq([["Grace", "Only this"]])

      {"user[name]" => " ", "user[email_address]" => "nobody", "user[bio]" => "x" * 201, "user[password]" => "p" * 73}.each do |field, value|
        res = patch("/users/me/profile", {field => value}, as: member)
        expect(res.code).to(eq("422"), field)
        expect(res.body).to(include("flash"), field)
      end
      expect(patch("/users/me/profile", {"user[email_address]" => "ada@example.test"}, as: member).code).to eq("422")
      expect(Server.db.execute("SELECT name, email_address FROM users WHERE id = ?", [member_id])).to eq([["Grace", email]])
    end

    it "end every session on a new password and start one for this browser" do
      other = sign_in_id(member_id)
      res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD}, as: member)
      expect(res.code).to eq("303")
      renewed = res["set-cookie"].split(";").first
      expect(get("/users/me/profile", as: renewed).code).to eq("200")
      [member, other].each { |cookie| expect(get("/users/me/profile", as: cookie)["location"]).to eq("/session/new") }
      email = Server.db.execute("SELECT email_address FROM users WHERE id = ?", [member_id]).flatten.first
      expect(post("/session", {email_address: email, password: Server::PASSWORD}).code).to eq("401")
      expect(post("/session", {email_address: email, password: "a new password"}).code).to eq("302")
    end

    it "keep and remove an avatar" do
      png = Vips::Image.black(64, 64).add(90).cast(:uchar).write_to_buffer(".png").b
      res = multipart("/users/me/profile", {"_method" => "patch"}, "user[avatar]", "me.png", png, as: member)
      expect(res.code).to eq("303")
      expect(avatars(member_id)).to eq(1)
      expect(get("/users/me/profile", as: member).body).to include(%(action="/users/me/avatar"))
      expect(delete("/users/me/avatar", as: member).code).to eq("303")
      expect(avatars(member_id)).to eq(0)
    end
  end

  context "the account page" do
    it "shows an administrator more than a member" do
      admin_page = get("/account/edit", as: admin)
      expect(admin_page.code).to eq("200")
      expect(admin_page.body).to include(%(name="account[name]"))
      expect(admin_page.body).to include(%(action="/account/users/#{member_id}"))
      expect(admin_page.body).to include(%(href="/account/bots"))
      member_page = get("/account/edit", as: member)
      expect(member_page.code).to eq("200")
      expect(member_page.body).not_to include(%(name="account[name]"))
      expect(member_page.body).not_to include("/account/users/")
      expect(member_page.body).to include("/join/#{Server::JOIN_CODE}")
      expect(get("/account", as: member)["location"]).to eq("/account/edit")

      {"/account/custom_styles/edit" => :get, "/account" => :patch, "/account/join_code" => :post, "/account/logo" => :delete,
       "/account/users/#{admin_id}" => :delete, "/account/custom_styles" => :patch}.each do |path, method|
        expect(send(method, path, as: member).code).to(eq("403"), "#{method} #{path}")
      end
      expect(patch("/account/users/#{admin_id}", {"user[role]" => "member"}, as: member).code).to eq("403")
      expect(delete("/account/logo").code).to eq("403")
      expect(get("/account/custom_styles/edit", as: admin).code).to eq("200")
    end

    it "loads the next members" do
      res = get("/account/users?page=1&format=turbo_stream", as: admin)
      expect(res.code).to eq("200")
      expect(res["content-type"]).to include("turbo-stream")
      expect(res.body).to include(%(target="next_page_container"))
    end

    it "keeps custom styles inside the style element" do
      css = "body { color: red } </style><script>alert(1)</script>"
      original = Server.db.execute("SELECT custom_styles FROM accounts").flatten.first
      res = patch("/account/custom_styles", {"account[custom_styles]" => css}, as: admin)
      expect([res.code, res["location"]]).to eq(["303", "/account/custom_styles/edit"])
      page = get("/users/me/profile", as: member).body
      expect(page).to include("body { color: red } <\\/style><script>alert(1)</script></style>")
      expect(page).not_to include("</style><script>alert(1)")
      sheet = get("/account/custom_styles.css", as: member)
      expect([sheet.code, sheet["content-type"], sheet.body]).to eq(["200", "text/css; charset=utf-8", css])
      expect(get("/account/custom_styles/edit", as: admin).body).to include("&lt;/style&gt;&lt;script&gt;")
      expect(patch("/account/custom_styles", {"account[custom_styles]" => "a" * 100_001}, as: admin).code).to eq("422")
    ensure
      Server.db.execute("UPDATE accounts SET custom_styles = ?", [original])
    end

    # On a server of its own: the account's name, join code and settings, and its only administrator.
    it "saves settings and keeps the last administrator" do
      app = Server::Fresh.new("DISABLE_SSL" => "true")
      app.start
      on(app) do
        owner = post("/first_run", {"user[name]" => "Owner", "user[email_address]" => "owner@example.test", "user[password]" => Server::PASSWORD})["set-cookie"].split(";").first
        code = app.db.execute("SELECT join_code FROM accounts").flatten.first
        joined = post("/join/#{code}", {"user[name]" => "Joe", "user[email_address]" => "joe@example.test", "user[password]" => Server::PASSWORD})
        joe = joined["set-cookie"].split(";").first
        joe_id = app.db.execute("SELECT id FROM users WHERE name = 'Joe'").flatten.first

        expect(patch("/account", {"account[name]" => " Dojo "}, as: owner).code).to eq("303")
        expect(patch("/account", {"account[name]" => ""}, as: owner).code).to eq("422")
        expect(app.db.execute("SELECT name FROM accounts").flatten).to eq(["Dojo"])
        expect(put("/account", {"account[settings][restrict_room_creation_to_administrators]" => "true"}, as: owner).code).to eq("303")
        expect(app.db.execute("SELECT settings FROM accounts").flatten.map { |s| JSON.parse(s) }).to eq([{"restrict_room_creation_to_administrators" => true}])
        expect(get("/rooms/opens/new", as: joe).code).to eq("403")
        expect(put("/account", {"account[settings][restrict_room_creation_to_administrators]" => "false"}, as: owner).code).to eq("303")
        expect(get("/rooms/opens/new", as: joe).code).to eq("200")

        expect(post("/account/join_code", as: owner).code).to eq("303")
        fresh_code = app.db.execute("SELECT join_code FROM accounts").flatten.first
        expect(fresh_code).not_to eq(code)
        expect(get("/join/#{code}").code).to eq("404")
        expect(get("/join/#{fresh_code}").code).to eq("200")

        logo = Vips::Image.black(120, 80).add(40).cast(:uchar).write_to_buffer(".png").b
        expect(multipart("/account", {"_method" => "patch"}, "account[logo]", "logo.png", logo, as: owner).code).to eq("303")
        expect(app.db.execute("SELECT COUNT(*) FROM active_storage_attachments WHERE record_type = 'Account' AND name = 'logo'").flatten).to eq([1])
        expect(get("/account/edit", as: owner).body).to include("Delete logo")
        expect(delete("/account/logo?v=1", as: owner).code).to eq("303")
        expect(app.db.execute("SELECT COUNT(*) FROM active_storage_attachments WHERE record_type = 'Account'").flatten).to eq([0])

        # The only administrator can be neither demoted, removed nor banned, even by a second one later.
        expect(patch("/account/users/1", {"user[role]" => "member"}, as: owner).code).to eq("422")
        expect(delete("/account/users/1", as: owner).code).to eq("422")
        expect(patch("/account/users/#{joe_id}", {"user[role]" => "administrator"}, as: owner).code).to eq("303")
        expect(patch("/account/users/1", {"user[role]" => "member"}, as: joe).code).to eq("303")
        expect(patch("/account/users/#{joe_id}", {"user[role]" => "member"}, as: joe).code).to eq("422")
        expect(delete("/account/users/#{joe_id}", as: joe).code).to eq("422")
        expect(delete("/account/users/#{joe_id}", as: owner).code).to eq("403")
        expect(post("/users/#{joe_id}/ban", as: owner).code).to eq("403")
        expect(app.db.execute("SELECT id, role FROM users ORDER BY id")).to eq([[1, 0], [2, 1]])
      end
    ensure
      app&.stop
    end
  end

  context "people" do
    it "change roles and are deactivated" do
      expect(patch("/account/users/#{member_id}", {"user[role]" => "administrator"}, as: admin).code).to eq("303")
      expect(role(member_id)).to eq([1])
      expect(put("/account/users/#{member_id}", {"user[role]" => "member"}, as: admin).code).to eq("303")
      expect(role(member_id)).to eq([0])
      expect(patch("/account/users/#{member_id}", {"user[role]" => "owner"}, as: admin).code).to eq("422")

      Server.insert(:memberships, room_id: LOBBY, user_id: member_id)
      direct = Server.insert(:rooms, name: nil, type: "Rooms::Direct", creator_id: member_id)
      Server.insert(:memberships, room_id: direct, user_id: member_id)
      expect(delete("/account/users/#{member_id}", as: admin).code).to eq("303")
      status, email = Server.db.execute("SELECT status, email_address FROM users WHERE id = ?", [member_id]).first
      expect(status).to eq(1)
      expect(email).to include("-deactivated-")
      expect(Server.db.execute("SELECT room_id FROM memberships WHERE user_id = ?", [member_id]).flatten).to eq([direct])
      expect(get("/", as: member)["location"]).to eq("/session/new")
      expect(get("/account/edit", as: admin).body).not_to include("/account/users/#{member_id}")
    end

    it "are banned and unbanned" do
      # Its own range: sessions_test uses 203.0.113.x for addresses it pushes over the sign-in limit.
      address = "192.0.2.#{rand(1..250)}"
      rogue_id = person("rogue#{SecureRandom.hex(4)}")
      Server.insert(:memberships, room_id: LOBBY, user_id: rogue_id)
      rogue = sign_in_id(rogue_id, x_forwarded_for: address)
      sign_in_id(rogue_id, x_forwarded_for: "10.1.2.3")
      message = say(LOBBY, "<p>spam</p>", as: rogue)
      Server.insert(:memberships, room_id: LOBBY, user_id: admin_id)
      kept = say(LOBBY, "<p>fine</p>", as: admin)

      expect(post("/users/#{rogue_id}/ban", as: member).code).to eq("403")
      expect(post("/users/#{admin_id}/ban", as: admin).code).to eq("422")
      res = post("/users/#{rogue_id}/ban", as: admin)
      expect([res.code, res["location"]]).to eq(["303", "/users/#{rogue_id}"])

      expect(Server.db.execute("SELECT status FROM users WHERE id = ?", [rogue_id]).flatten).to eq([2])
      expect(Server.db.execute("SELECT ip_address FROM bans WHERE user_id = ?", [rogue_id]).flatten).to eq([address])
      expect(Server.db.execute("SELECT COUNT(*) FROM sessions WHERE user_id = ?", [rogue_id]).flatten).to eq([0])
      expect(Server.db.execute("SELECT COUNT(*) FROM messages WHERE creator_id = ?", [rogue_id]).flatten).to eq([0])
      expect(Server.db.execute("SELECT COUNT(*) FROM messages WHERE id = ?", [message]).flatten).to eq([0])
      expect(Server.db.execute("SELECT COUNT(*) FROM messages WHERE id = ?", [kept]).flatten).to eq([1])
      expect(get("/", as: rogue)["location"]).to eq("/session/new")
      email = Server.db.execute("SELECT email_address FROM users WHERE id = ?", [rogue_id]).flatten.first
      expect(post("/session", {email_address: email, password: Server::PASSWORD}, x_forwarded_for: address).code).to eq("429")
      expect(post("/session", {email_address: email, password: Server::PASSWORD}, x_forwarded_for: "198.18.0.1").code).to eq("401")
      expect(get("/account/edit", as: admin).body).to include("banned")
      expect(get("/account/edit", as: member).body).not_to include(Server.db.execute("SELECT name FROM users WHERE id = ?", [rogue_id]).flatten.first)
      expect(get("/users/#{rogue_id}", as: admin).body).to include("Remove ban")

      expect(delete("/users/#{rogue_id}/ban", as: member).code).to eq("403")
      expect(delete("/users/#{rogue_id}/ban", as: admin).code).to eq("303")
      expect(Server.db.execute("SELECT status FROM users WHERE id = ?", [rogue_id]).flatten).to eq([0])
      expect(Server.db.execute("SELECT COUNT(*) FROM bans WHERE user_id = ?", [rogue_id]).flatten).to eq([0])
      expect(post("/session", {email_address: email, password: Server::PASSWORD}, x_forwarded_for: address).code).to eq("302")
    end
  end

  it "transfers a session by link" do
    link = get("/users/me/profile", as: member).body[%r{/session/transfers/([^"]+)"}, 1]
    page = get("/session/transfers/#{link}")
    expect(page.code).to eq("200")
    expect(page.body).to include(%(action="/session/transfers/#{link}"))

    res = put("/session/transfers/#{link}")
    expect([res.code, res["location"]]).to eq(["303", "/"])
    cookie = res["set-cookie"].split(";").first
    expect(get("/users/me/profile", as: cookie).body).to include(Server.db.execute("SELECT name FROM users WHERE id = ?", [member_id]).flatten.first)

    expired = Campfire::Tokens.generate(member_id.to_s, "transfer", Time.now.to_i - 1)
    avatar = Campfire::Tokens.generate(member_id.to_s, "avatar")
    [expired, avatar, "#{link}x", "nonsense"].each do |token|
      res = put("/session/transfers/#{token}")
      expect(res.code).to(eq("400"), token)
      expect(res["set-cookie"]).to be_nil
    end

    bot = Server.insert(:users, name: "Transfer bot", role: 2, bot_token: SecureRandom.hex(6))
    expect(put("/session/transfers/#{Campfire::Tokens.generate(bot.to_s, "transfer", Time.now.to_i + 60)}").code).to eq("400")
    Server.db.execute("UPDATE users SET status = 1 WHERE id = ?", [member_id])
    expect(put("/session/transfers/#{link}").code).to eq("400")
  end

  it "draws a QR code" do
    url = "http://campfire.test/session/transfers/abc--123"
    res = get("/qr_code/#{[url].pack("m0").tr("+/", "-_")}", as: member)
    expect(res.code).to eq("200")
    expect(res["content-type"]).to eq("image/svg+xml")
    expect(res.body).to eq(RQRCode::QRCode.new(url).as_svg(viewbox: true, fill: :white, color: :black))
    expect(get("/qr_code/%25%25%25", as: member).code).to eq("400")
    expect(get("/qr_code/#{["x" * 5000].pack("m0").tr("+/", "-_")}", as: member).code).to eq("400")
    expect(get("/qr_code/#{[url].pack("m0").tr("+/", "-_")}")["location"]).to eq("/session/new")
  end
end
