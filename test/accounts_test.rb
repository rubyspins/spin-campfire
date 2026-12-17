# frozen_string_literal: true

require "test_helper"

class AccountsTest < CampfireTest
  def test_first_run_once_an_account_exists
    assert_equal "/", get("/first_run")["location"]
    assert_equal "/", post("/first_run", person("late"))["location"]
    assert_equal [1], Server.db.execute("SELECT COUNT(*) FROM accounts").flatten
  end

  # On a server of its own, with an empty database and SSL on.
  def test_first_run
    app = Server::Fresh.new
    app.start
    on(app) do
      assert_equal "/first_run", get("/")["location"]
      assert_equal "/first_run", get("/session/new")["location"]
      assert_equal "200", get("/first_run").code
      assert_equal "422", post("/first_run", person("ada").merge("user[name]" => " ")).code

      assert_equal 2, app.workers.size
      answers = Array.new(2) { |i| Thread.new { post("/first_run", person("admin#{i}")) } }.map(&:value)
      assert_equal [1, 1, 1], %w[accounts users rooms].map { |table| app.db.execute("SELECT COUNT(*) FROM #{table}").flatten.first }
      assert_equal [[1, "All Talk", "Rooms::Open", 1]], app.db.execute("SELECT r.id, r.name, r.type, m.user_id FROM rooms r JOIN memberships m ON m.room_id = r.id")
      assert_equal [1], app.db.execute("SELECT role FROM users").flatten
      assert_equal ["/", "/"], answers.map { |res| res["location"] }

      cookie = answers.map { |res| res["set-cookie"] }.compact
      assert_equal 1, cookie.size
      assert_match(/;\s*secure/i, cookie.first)
      assert_equal "/rooms/1", get("/", as: cookie.first.split(";").first)["location"]
      assert_equal "/", get("/first_run")["location"]
      assert_equal "/session/new", get("/rooms/1")["location"]
    end
  ensure
    app&.stop
  end

  def test_join_with_a_wrong_code
    ["/join/wrong", "/join/#{Server::JOIN_CODE}x", "/join/"].each do |path|
      assert_equal "404", get(path).code, path
      assert_equal "404", post(path, person("stranger")).code, path
    end
  end

  def test_join_with_a_used_email_address
    res = post("/join/#{Server::JOIN_CODE}", person("eve"))
    assert_equal "409", res.code
    assert_nil res["set-cookie"]
    assert_equal [1], Server.db.execute("SELECT COUNT(*) FROM users WHERE email_address = 'eve@example.test'").flatten
  end

  def test_join_refuses_missing_fields
    {"user[name]" => "", "user[email_address]" => "nobody", "user[password]" => ""}.each do |field, value|
      assert_equal "422", post("/join/#{Server::JOIN_CODE}", person("blank").merge(field => value)).code, field
    end
  end

  def test_join
    form = get("/join/#{Server::JOIN_CODE}")
    assert_equal "200", form.code
    assert_includes form.body, %(action="/join/#{Server::JOIN_CODE}")

    name = "joiner#{rand(10**9)}"
    res = post("/join/#{Server::JOIN_CODE}", person(name))
    assert_equal ["303", "/"], [res.code, res["location"]]
    id = Server.db.execute("SELECT id FROM users WHERE email_address = ? AND role = 0", ["#{name}@example.test"]).flatten.first
    open_rooms = Server.db.execute("SELECT id FROM rooms WHERE type = 'Rooms::Open' ORDER BY id").flatten
    assert_equal open_rooms, Server.db.execute("SELECT room_id FROM memberships WHERE user_id = ? ORDER BY room_id", [id]).flatten
    assert_equal "/rooms/#{open_rooms.first}", get("/", as: res["set-cookie"].split(";").first)["location"]
    assert_equal "303", post("/session", {email_address: "#{name}@example.test", password: Server::PASSWORD}).code
  end

  private

  def person(name)
    {"user[name]" => name.capitalize, "user[email_address]" => "#{name}@example.test", "user[password]" => Server::PASSWORD}
  end

  # Sends this test's requests to app.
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
    refute_equal "500", res.code, "#{method} #{path}\n#{@app.log.lines.last(5).join}"
    res
  end
end
