# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/server"
require_relative "support/cable_client"

Server.start
Minitest.after_run { Server.stop }

class CampfireTest < Minitest::Test
  PRIVATE = 1
  LOBBY = 2

  def get(path, as: nil, **headers) = request(:Get, path, as: as, headers: headers)
  def post(path, form = {}, as: nil, **headers) = request(:Post, path, as: as, form: form, headers: headers)
  def delete(path, as: nil, **headers) = request(:Delete, path, as: as, headers: headers)

  def request(method, path, as: nil, form: nil, headers: {})
    req = Net::HTTP.const_get(method).new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    req.set_form_data(form) if form
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    res
  end

  # Signs in and returns the cookie to pass as `as:`.
  def sign_in(name)
    res = post("/session", {email_address: "#{name}@example.test", password: Server::PASSWORD})
    assert_equal "303", res.code
    res["set-cookie"].split(";").first
  end

  def say(room, body, as:)
    res = post("/rooms/#{room}/messages", {"message[body]" => body}, as: as)
    assert_equal "200", res.code, res.body
    res.body[/id="message_(\d+)"/, 1].to_i
  end
end
