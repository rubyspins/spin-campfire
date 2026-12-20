require "spec_helper"

module AccountsHelpers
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
    expect(res.code).not_to(eq("500"), "#{method} #{path}\n#{@app.log.lines.last(5).join}")
    res
  end
end

include AccountsHelpers

describe "Accounts" do
  context "first run" do
    it "is closed once an account exists" do
      expect(get("/first_run")["location"]).to eq("/")
      expect(post("/first_run", person("late"))["location"]).to eq("/")
      expect(Server.db[:accounts].count).to eq(1)
    end

    # On a server of its own, with an empty database and SSL on.
    context "on an empty database" do
      let!(:app) { Server::Fresh.new.tap(&:start) }
      after { app.stop }

      it "sends everyone to the setup page, which wants a name" do
        on(app) do
          expect(get("/")["location"]).to eq("/first_run")
          expect(get("/session/new")["location"]).to eq("/first_run")
          expect(get("/first_run").code).to eq("200")
          expect(post("/first_run", person("ada").merge("user[name]" => " ")).code).to eq("422")
        end
      end

      it "makes one account, administrator and room when two people set up at once" do
        expect(app.workers.size).to eq(2)
        answers = on(app) { Array.new(2) { |i| Thread.new { post("/first_run", person("admin#{i}")) } }.map(&:value) }
        expect(answers.map { |res| res["location"] }).to eq(["/", "/"])
        expect(answers.count { |res| res["set-cookie"] }).to eq(1)
        expect(%w[accounts users rooms].map { |table| app.db[table].count }).to eq([1, 1, 1])
        expect(app.db[:rooms].join(:memberships, room_id: :id).select_rows(rooms: %i[id name type], memberships: :user_id)).to eq([[1, "All Talk", "Rooms::Open", 1]])
        expect(app.db[:users].get(:role)).to eq(1)
      end

      it "signs the administrator in to the first room with a secure cookie" do
        on(app) do
          cookie = post("/first_run", person("ada"))["set-cookie"]
          expect(cookie).to match(/;\s*secure/i)
          expect(get("/", as: cookie.split(";").first)["location"]).to eq("/rooms/1")
          expect(get("/first_run")["location"]).to eq("/")
          expect(get("/rooms/1")["location"]).to eq("/session/new")
        end
      end
    end
  end

  context "joining" do
    it "needs the right code" do
      ["/join/wrong", "/join/#{Server::JOIN_CODE}x", "/join/"].each do |path|
        expect(get(path).code).to(eq("404"), path)
        expect(post(path, person("stranger")).code).to(eq("404"), path)
      end
    end

    it "refuses an email address in use" do
      res = post("/join/#{Server::JOIN_CODE}", person("eve"))
      expect(res.code).to eq("409")
      expect(res["set-cookie"]).to be_nil
      expect(Server.db[:users].where(email_address: "eve@example.test").count).to eq(1)
    end

    it "refuses missing fields" do
      {"user[name]" => "", "user[email_address]" => "nobody", "user[password]" => ""}.each do |field, value|
        expect(post("/join/#{Server::JOIN_CODE}", person("blank").merge(field => value)).code).to(eq("422"), field)
      end
    end

    it "adds the person to every open room" do
      form = get("/join/#{Server::JOIN_CODE}")
      expect(form.code).to eq("200")
      expect(form.body).to include(%(action="/join/#{Server::JOIN_CODE}"))

      name = "joiner#{rand(10**9)}"
      res = post("/join/#{Server::JOIN_CODE}", person(name))
      expect([res.code, res["location"]]).to eq(["303", "/"])
      id = Server.db[:users].where(email_address: "#{name}@example.test", role: 0).get(:id)
      open_rooms = Server.db[:rooms].where(type: "Rooms::Open").order(:id).select_map(:id)
      expect(Server.db[:memberships].where(user_id: id).order(:room_id).select_map(:room_id)).to eq(open_rooms)
      expect(get("/", as: res["set-cookie"].split(";").first)["location"]).to eq("/rooms/#{open_rooms.first}")
      expect(post("/session", {email_address: "#{name}@example.test", password: Server::PASSWORD}).code).to eq("302")
    end
  end
end
