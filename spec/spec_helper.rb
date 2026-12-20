# bin/test runs CRuby with frozen string literals, as Spinel has them.
raise "run the tests with bin/test (--enable-frozen-string-literal)" unless "".frozen?

require "spin_spec/autorun"
require_relative "support/server"
require_relative "support/cable_client"

Server.start
SpinSpec.after_suite { Server.stop }

# What every spec calls: requests to the app, and people and messages in it.
module CampfireHelpers
  PRIVATE = 1
  LOBBY = 2

  def get(path, as: nil, **headers) = request(:Get, path, as: as, headers: headers)
  def post(path, form = {}, as: nil, **headers) = request(:Post, path, as: as, form: form, headers: headers)
  def patch(path, form = {}, as: nil, **headers) = request(:Patch, path, as: as, form: form, headers: headers)
  def put(path, form = {}, as: nil, **headers) = request(:Put, path, as: as, form: form, headers: headers)
  def delete(path, as: nil, **headers) = request(:Delete, path, as: as, headers: headers)

  def request(method, path, as: nil, form: nil, headers: {})
    req = Net::HTTP.const_get(method).new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    req.set_form_data(form) if form
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    expect(res.code).not_to(eq("500"), "#{method} #{path}\n#{Server.log.lines.last(5).join}")
    res
  end

  # Signs in and returns the cookie to pass as `as:`.
  def sign_in(name)
    res = post("/session", {email_address: "#{name}@example.test", password: Server::PASSWORD})
    expect(res.code).to eq("302")
    res["set-cookie"].split(";").first
  end

  # Adds someone who can sign in as name. They are in no room.
  def person(name, **values)
    digest = Server.db.execute("SELECT password_digest FROM users WHERE id = 1").flatten.first
    Server.insert(:users, name: name.capitalize, email_address: "#{name}@example.test", password_digest: digest, **values)
  end

  def members(room) = Server.db.execute("SELECT user_id FROM memberships WHERE room_id = ? ORDER BY user_id", [room]).flatten

  def say(room, body, as:)
    res = post("/rooms/#{room}/messages", {"message[body]" => body}, as: as)
    expect(res.code).to(eq("200"), res.body)
    res.body[/id="message_(\d+)"/, 1].to_i
  end
end

include CampfireHelpers
