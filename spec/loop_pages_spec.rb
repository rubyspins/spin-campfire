require "spec_helper"

# Pages answered from the event loop, before filters and the router (bin/campfire.rb).
# One worker, so a page kept by one request is the page the next request finds, and the
# same app with and without a thread pool, because cached_get now works in both.
module LoopPages
  ADA = 1
  EVE = 2
  LOBBY = 1
  PRIVATE = 2
  ROOM_PAGES = ["/rooms/#{LOBBY}", "/rooms/#{LOBBY}/messages"].freeze
  READER_PAGES = ["/users/me/sidebar", "/searches"].freeze

  class << self
    def app(threads)
      @apps ||= {}
      @apps[threads] ||= begin
        app = Server::Fresh.new("DISABLE_SSL" => "true", "WORKERS" => "1", "THREADS" => threads.to_s,
          "SPINEL_FIBER_STACK" => "1M")
        seed(app.db)
        app.start
        SpinSpec.after_suite { app.stop }
        app
      end
    end

    def seed(db)
      digest = BCrypt::Password.create(Server::PASSWORD, cost: 5).to_s
      row = {created_at: Server::NOW, updated_at: Server::NOW}
      db[:accounts].insert(row.merge(name: "Campfire", join_code: "code"))
      db[:users].insert(row.merge(name: "Ada", email_address: "ada@example.test", password_digest: digest))
      db[:users].insert(row.merge(name: "Eve", email_address: "eve@example.test", password_digest: digest))
      db[:rooms].insert(row.merge(name: "Lobby", type: "Rooms::Open", creator_id: ADA))
      db[:rooms].insert(row.merge(name: "Private", type: "Rooms::Closed", creator_id: ADA))
      [[LOBBY, ADA], [LOBBY, EVE], [PRIVATE, ADA]].each do |room, user|
        db[:memberships].insert(row.merge(room_id: room, user_id: user))
      end
    end
  end
end

[4, 0].each do |threads|
  describe "Pages on the event loop (THREADS=#{threads})" do
    app_threads = threads
    define_method(:app) { LoopPages.app(app_threads) }

    # Requests go to this spec's own server, not the shared one.
    def request(method, path, as: nil, form: nil, headers: {})
      req = Net::HTTP.const_get(method).new(path)
      headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
      req["cookie"] = as if as
      req.set_form_data(form) if form
      res = Net::HTTP.start("127.0.0.1", app.port) { |http| http.request(req) }
      res.body&.force_encoding(Encoding::UTF_8)
      res
    end

    def sign_in_as(name)
      res = request(:Post, "/session", form: {email_address: "#{name}@example.test", password: Server::PASSWORD})
      expect(res.code).to eq("302")
      res["set-cookie"].split(";").first
    end

    # The messages page answers 204 while the room is empty, so tests that read it post
    # a message first; each needs its own client_message_id.
    def say(cookie, body)
      posted = request(:Post, "/rooms/#{LoopPages::LOBBY}/messages", as: cookie,
        form: {"message[body]" => body, "message[client_message_id]" => "loop-#{body.hash.abs}"})
      expect(posted.code).to(eq("200"), posted.body)
    end

    # Twice: the first renders and keeps the page, the second can come from the loop.
    def warm(path, cookie)
      request(:Get, path, as: cookie)
      request(:Get, path, as: cookie)
    end

    it "serves a warm room page and its messages byte for byte" do
      ada = sign_in_as("ada")
      say(ada, "a line to read")
      LoopPages::ROOM_PAGES.each do |path|
        first = request(:Get, path, as: ada)
        expect(first.code).to(eq("200"), first.body)
        again = request(:Get, path, as: ada)
        expect([again.code, again.body]).to eq(["200", first.body])
        expect(again["etag"]).to eq(first["etag"])
      end
    end

    it "answers If-None-Match and HEAD as the route does" do
      ada = sign_in_as("ada")
      warm("/rooms/#{LoopPages::LOBBY}", ada)
      tag = request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada)["etag"]
      expect(tag).not_to be_nil
      fresh = request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada, headers: {if_none_match: tag})
      expect([fresh.code, fresh.body.to_s]).to eq(["304", ""])
      head = request(:Head, "/rooms/#{LoopPages::LOBBY}", as: ada)
      expect([head.code, head.body.to_s]).to eq(["200", ""])
    end

    it "refuses a room the reader is not in, warm or not" do
      ada = sign_in_as("ada")
      eve = sign_in_as("eve")
      warm("/rooms/#{LoopPages::PRIVATE}", ada)
      res = request(:Get, "/rooms/#{LoopPages::PRIVATE}", as: eve)
      expect(res.code).to eq("302")
      expect(request(:Get, "/rooms/#{LoopPages::PRIVATE}/messages", as: eve).code).to eq("404")
    end

    it "refuses a reader removed from the room on the next request" do
      ada = sign_in_as("ada")
      warm("/rooms/#{LoopPages::LOBBY}", ada)
      expect(request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada).code).to eq("200")

      app.db[:memberships].where(room_id: LoopPages::LOBBY, user_id: LoopPages::ADA).delete
      expect(request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada).code).to eq("302")
      expect(request(:Get, "/rooms/#{LoopPages::LOBBY}/messages", as: ada).code).to eq("404")

      app.db[:memberships].insert(room_id: LoopPages::LOBBY, user_id: LoopPages::ADA,
        created_at: Server::NOW, updated_at: Server::NOW)
    end

    it "refuses a signed-out session on the next request" do
      ada = sign_in_as("ada")
      warm("/rooms/#{LoopPages::LOBBY}", ada)
      expect(request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada).code).to eq("200")

      expect(request(:Delete, "/session", as: ada).code).to eq("303")
      res = request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada)
      expect([res.code, URI(res["location"].to_s).path]).to eq(["302", "/session/new"])
    end

    it "refuses a request with no cookie" do
      ada = sign_in_as("ada")
      warm("/rooms/#{LoopPages::LOBBY}", ada)
      res = request(:Get, "/rooms/#{LoopPages::LOBBY}")
      expect([res.code, URI(res["location"].to_s).path]).to eq(["302", "/session/new"])
    end

    it "serves the sidebar and the search page to a verified reader only" do
      ada = sign_in_as("ada")
      LoopPages::READER_PAGES.each do |path|
        first = request(:Get, path, as: ada)
        expect(first.code).to(eq("200"), first.body)
        again = request(:Get, path, as: ada)
        expect([again.code, again.body]).to eq(["200", first.body])
        expect(request(:Get, path).code).to eq("302")
      end
    end

    it "keeps serving avatars and assets from the loop" do
      ada = sign_in_as("ada")
      warm("/rooms/#{LoopPages::LOBBY}", ada)
      token = request(:Get, "/rooms/#{LoopPages::LOBBY}", as: ada).body[%r{/users/([^/"]+)/avatar}, 1]
      expect(token).not_to be_nil
      2.times { expect(request(:Get, "/users/#{token}/avatar", as: ada).code).to eq("200") }
    end

    it "shows a new message on the very next read" do
      ada = sign_in_as("ada")
      say(ada, "an older line")
      warm("/rooms/#{LoopPages::LOBBY}/messages", ada)
      say(ada, "a fresh line")
      expect(request(:Get, "/rooms/#{LoopPages::LOBBY}/messages", as: ada).body).to include("a fresh line")
    end

    it "still updates last_room, and only when it changes" do
      ada = sign_in_as("ada")
      first = request(:Get, "/rooms/#{LoopPages::PRIVATE}", as: ada)
      expect(first["set-cookie"].to_s).to include("last_room=#{LoopPages::PRIVATE}")
      again = request(:Get, "/rooms/#{LoopPages::PRIVATE}", as: "#{ada}; last_room=#{LoopPages::PRIVATE}")
      expect(again["set-cookie"].to_s).not_to include("last_room")
    end
  end
end
