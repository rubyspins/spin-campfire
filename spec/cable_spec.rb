require "spec_helper"

module CableHelpers
  def admin
    name = "chief#{rand(1 << 40)}"
    person(name, role: 1)
    sign_in(name)
  end

  def arrives(tab, action, target, text = "")
    frame = tab.wait { |found| found["message"].to_s.include?(%(action="#{action}" target="#{target}")) }
    expect(frame).to(be_truthy, "no #{action} of #{target}")
    expect(frame["message"]).to include(text)
    frame["message"]
  end

  # The signed name a room's page subscribes with.
  def stream(cookie, room = PRIVATE) = get("/rooms/#{room}", as: cookie).body[/channel="RoomMessagesChannel" signed-stream-name="([^"]+)"/, 1]

  def connect(cookie, **options) = CableClient.new(Server.port, cookie, **options).tap { |tab| clients << tab }

  # One tab per worker: with one paused, the other accepts.
  def on_each_worker(cookie)
    workers = Server.workers
    expect(workers.size).to eq(2)
    workers.map do |paused|
      # Paused while it held the write lock, it would stall the other worker past the welcome.
      Server.db.transaction(immediate: true) { Process.kill("STOP", paused.to_i) }
      connect(cookie).tap { |tab| expect(tab.wait_type("welcome")).to be_truthy }
    ensure
      Process.kill("CONT", paused.to_i)
    end
  end

  # A person's membership of the lobby.
  def place(user)
    Server.db[:memberships].where(room_id: 2, user_id: user).select(:connections, :connected_at, :unread_at).first
  end

  def wait_until
    100.times { yield ? (return true) : sleep(0.05) }
    raise "never happened"
  end
end

include CableHelpers

describe "Action Cable" do
  let(:ada) { sign_in("ada") }
  let(:clients) { [] }
  after { clients.each(&:close) }

  context "connecting" do
    it "speaks the Action Cable protocol" do
      tab = connect(ada)
      expect(tab.wait_type("welcome")).to be_truthy
      expect(tab.protocol).to eq("actioncable-v1-json")
      expect(tab.wait_type("ping", 4)).to be_truthy
    end

    it "confirms the heartbeat the composer waits for" do
      tab = connect(ada)
      identifier = tab.command("subscribe", "HeartbeatChannel")
      expect(tab.wait_type("confirm_subscription")["identifier"]).to eq(identifier)
    end

    it "refuses another site" do
      expect(get("/cable", as: ada, origin: "https://evil.example").code).to eq("403")
      expect(connect(ada, origin: "https://evil.example").wait_closed).to be_truthy
      expect(connect(ada, origin: "http://127.0.0.1:#{Server.port}").wait_type("welcome")).to be_truthy
    end

    it "survives damaged commands" do
      ["nonsense", "[1]", "x" * 17_000].each do |text|
        tab = connect(ada)
        expect(tab.wait_type("welcome")).to be_truthy
        tab.send_text(text)
        expect(tab.wait_closed).to(be_a(Integer), text[0, 20])
      end
      tab = connect(ada)
      ["[]", "7", "{}", '{"channel":7}', '{"channel":"NoChannel"}', '{"channel":"PresenceChannel","room_id":"1x2"}', '{"channel":"RoomChannel","room_id":[1]}'].each do |identifier|
        tab.send_text(JSON.generate({command: "subscribe", identifier: identifier}))
        expect(tab.wait { |frame| frame["type"] == "reject_subscription" && frame["identifier"] == identifier }).to(be_truthy, identifier)
      end
      tab.perform("unknown", "present")
      tab.send_text(JSON.generate({command: 4, identifier: nil}))
      tab.join("HeartbeatChannel")
    end
  end

  context "subscribing" do
    it "rejects a room the user is not in" do
      tab = connect(sign_in("eve"))
      identifier = tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: stream(ada))
      expect(tab.wait_type("reject_subscription")["identifier"]).to eq(identifier)
      say(1, "<p>not for Eve</p>", as: ada)
      expect(tab.wait(0.5) { |frame| frame["message"].to_s.include?("not for Eve") }).to be_nil
    end

    it "rejects a stream name the app did not sign" do
      tab = connect(ada)
      name = stream(ada)
      [name.sub("--", "--0"), "room:1:messages", nil].each do |forged|
        identifier = tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: forged)
        expect(tab.wait { |frame| frame["type"] == "reject_subscription" && frame["identifier"] == identifier }).to be_truthy
      end
    end

    it "limits the subscriptions of a socket" do
      tab = connect(ada)
      32.times { |index| tab.join("HeartbeatChannel", index: index) }
      tab.command("subscribe", "HeartbeatChannel", index: 33)
      expect(tab.wait_type("reject_subscription")).to be_truthy
    end

    it "refuses rooms of others on every channel" do
      tab = connect(sign_in("eve"))
      %w[RoomChannel PresenceChannel TypingNotificationsChannel].each do |channel|
        tab.command("subscribe", channel, room_id: PRIVATE)
      end
      expect(tab.wait { tab.frames.count { |frame| frame["type"] == "reject_subscription" } == 3 }).to be_truthy
      sidebar = get("/users/me/sidebar", as: ada).body[/signed-stream-name="([^"]+)"/, 1]
      tab.join("Turbo::StreamsChannel", signed_stream_name: sidebar) # "rooms" is everyone's
      own = get("/users/me/sidebar", as: ada).body.scan(/signed-stream-name="([^"]+)"/).flatten.last
      identifier = tab.command("subscribe", "Turbo::StreamsChannel", signed_stream_name: own)
      expect(tab.wait { |frame| frame["type"] == "reject_subscription" && frame["identifier"] == identifier }).to be_truthy
    end
  end

  context "messages" do
    it "delivers long ones to every tab on both workers" do
      tabs = on_each_worker(ada) + on_each_worker(ada)
      name = stream(ada)
      tabs.each { |tab| tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: name) }
      tabs.each { |tab| expect(tab.wait_type("confirm_subscription")).to be_truthy }
      id = say(1, "<p>#{"long " * 900}</p>", as: ada)
      frames = tabs.map { |tab| tab.wait { |frame| frame["message"].to_s.include?(%(id="message_#{id}")) } }
      expect(frames.all?).to be_truthy
      expect(frames.first["message"].bytesize).to(be > 2000)
    end

    it "shows edits, boosts and deletions on open pages" do
      tab = connect(ada)
      tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: stream(ada))
      expect(tab.wait_type("confirm_subscription")).to be_truthy
      id = say(1, "<p>first</p>", as: ada)
      arrives(tab, "append", "messages_room_1", "first")
      patch("/messages/#{id}", {"message[body]" => "<p>second</p>"}, as: ada)
      arrives(tab, "replace", "presentation_message_#{id}", "second")
      post("/messages/#{id}/boosts", {"boost[content]" => "nice"}, as: ada)
      boost = arrives(tab, "append", "boosts_message_#{id}", "nice")[/id="boost_(\d+)"/, 1]
      delete("/messages/#{id}/boosts/#{boost}", as: ada)
      arrives(tab, "remove", "boost_#{boost}")
      delete("/messages/#{id}", as: ada)
      arrives(tab, "remove", "message_#{id}")
    end

    it "catches a tab up after it loses its socket" do
      tab = connect(ada)
      tab.join("RoomMessagesChannel", signed_stream_name: stream(ada))
      since = (Time.now.to_f * 1000).to_i
      tab.close
      id = say(PRIVATE, "<p>while offline</p>", as: ada)
      missed = get("/rooms/1/refresh?since=#{since}", as: ada).body
      expect(missed).to include(%(id="message_#{id}"))
    end
  end

  context "presence" do
    it "sends typing to the room on both workers" do
      tabs = on_each_worker(sign_in("eve"))
      ids = tabs.map { |tab| tab.join("TypingNotificationsChannel", room_id: LOBBY) }
      tab = connect(ada)
      typing = tab.join("TypingNotificationsChannel", room_id: LOBBY)
      %w[start stop].each do |action|
        tab.perform(typing, action)
        tabs.zip(ids) do |tab, id|
          expect(tab.message(id) { |message| message["action"] == action }["user"]).to eq({"id" => 1, "name" => "Ada"})
        end
      end
      tab.perform(typing, "shout")
      expect(tabs.first.message(ids.first, 0.3) { |message| message["action"] == "shout" }).to be_nil
    end

    it "marks rooms unread and read" do
      eve = sign_in("eve")
      tabs = on_each_worker(eve)
      unread = tabs.map { |tab| tab.join("UnreadRoomsChannel") }
      read = tabs.map { |tab| tab.join("ReadRoomsChannel") }
      say(LOBBY, "<p>unread</p>", as: ada)
      ats = tabs.zip(unread).map { |tab, id| tab.message(id) { |message| message["roomId"] == LOBBY }["at"] }
      expect(ats.uniq.size).to eq(1)
      expect(place(2)["unread_at"]).not_to be_nil

      # Opening the room in one tab reads it in all.
      here = tabs.first.join("PresenceChannel", room_id: LOBBY)
      tabs.zip(read) do |tab, id|
        expect(tab.message(id) { |message| message["room_id"] == LOBBY }["at"]).to(be >= ats.first)
      end
      expect(place(2)["unread_at"]).to be_nil
      say(LOBBY, "<p>seen</p>", as: ada)
      expect(place(2)["unread_at"]).to be_nil

      say(PRIVATE, "<p>not Eve's</p>", as: ada)
      expect(tabs.first.message(unread.first, 0.3) { |message| message["roomId"] == PRIVATE }).to be_nil
      tabs.first.leave(here)
      wait_until { place(2)["connections"].zero? }
      say(LOBBY, "<p>missed</p>", as: ada)
      expect(place(2)["unread_at"]).not_to be_nil
    end

    it "counts tabs and forgets them" do
      first, second = on_each_worker(ada)
      here = first.join("PresenceChannel", room_id: LOBBY)
      second.join("PresenceChannel", room_id: LOBBY)
      wait_until { place(1)["connections"] == 2 }
      first.perform(here, "present") # already counted
      first.perform(here, "refresh")
      first.perform(here, "absent")
      first.perform(here, "absent")
      wait_until { place(1)["connections"] == 1 }
      expect(place(1)["connected_at"]).not_to be_nil
      first.perform(here, "present")
      wait_until { place(1)["connections"] == 2 }

      # Closing a tab without a word counts it out.
      first.close
      second.close
      wait_until { place(1)["connections"].zero? }
      expect(place(1)["connected_at"]).to be_nil
    end

    it "expires a count left by a lost worker" do
      Server.db[:memberships].where(room_id: 2, user_id: 1).update(connections: 7, connected_at: "2026-01-01 00:00:00.000000")
      say(LOBBY, "<p>while away</p>", as: sign_in("eve"))
      expect(place(1)["unread_at"]).not_to be_nil
      tab = connect(ada)
      tab.join("PresenceChannel", room_id: LOBBY)
      expect(place(1)["connections"]).to eq(1)
    end
  end

  context "sidebar" do
    it "follows room changes" do
      eve = sign_in("eve")
      streams = get("/users/me/sidebar", as: eve).body.scan(/signed-stream-name="([^"]+)"/).flatten
      expect(streams.size).to eq(2)
      tabs = on_each_worker(eve)
      tabs.each { |tab| streams.each { |name| tab.join("Turbo::StreamsChannel", signed_stream_name: name) } }

      id = post("/rooms/closeds", {"room[name]" => "Plans", "user_ids[]" => "2"}, as: ada)["location"][/\d+/].to_i
      tabs.each { |tab| arrives(tab, "prepend", "shared_rooms", "Plans") }
      patch("/rooms/closeds/#{id}", [["room[name]", "Big plans"], ["user_ids[]", 1], ["user_ids[]", 2]], as: ada)
      tabs.each { |tab| expect(tab.wait { |frame| frame["message"].to_s.include?("Big plans") }).to be_truthy }
      put("/rooms/#{id}/involvement", {"involvement" => "invisible"}, as: eve)
      tabs.each { |tab| arrives(tab, "remove", "list_room_#{id}") }
      tabs.each { |tab| tab.frames.clear }
      put("/rooms/#{id}/involvement", {"involvement" => "everything"}, as: eve)
      tabs.each { |tab| arrives(tab, "prepend", "shared_rooms", "Big plans") }
      tabs.each { |tab| tab.frames.clear }
      delete("/rooms/#{id}", as: ada)
      tabs.each { |tab| arrives(tab, "remove", "list_room_#{id}") }

      kim = person("kim")
      ping = post("/rooms/directs", [["user_ids[]", 2], ["user_ids[]", kim]], as: ada)["location"][/\d+/].to_i
      tabs.each { |tab| expect(arrives(tab, "prepend", "direct_rooms")).to include("list_room_#{ping}") }
    ensure
      delete("/rooms/directs/#{ping}", as: ada) if ping
      Server.db[:users].where(id: kim).delete if kim
    end

    it "never shows others a private room" do
      tab = connect(sign_in("eve"))
      name = get("/users/me/sidebar", as: ada).body[/signed-stream-name="([^"]+)"/, 1]
      tab.join("Turbo::StreamsChannel", signed_stream_name: name)
      id = post("/rooms/closeds", {"room[name]" => "Surprise party", "user_ids[]" => "1"}, as: ada)["location"][/\d+/].to_i
      arrives(tab, "remove", "list_room_#{id}")
      expect(tab.frames.any? { |frame| frame["message"].to_s.include?("Surprise") }).to be_falsey
      delete("/rooms/#{id}", as: ada)
    end
  end

  context "losing access" do
    it "stops a removed person from hearing the room at once" do
      id = post("/rooms/closeds", {"room[name]" => "Crew", "user_ids[]" => "2"}, as: ada)["location"][/\d+/].to_i
      eve = sign_in("eve")
      name = stream(eve, id)
      tabs = on_each_worker(eve)
      tabs.each do |tab|
        tab.join("RoomMessagesChannel", signed_stream_name: name)
        tab.join("PresenceChannel", room_id: id)
        tab.join("TypingNotificationsChannel", room_id: id)
        tab.join("HeartbeatChannel")
      end
      patch("/rooms/closeds/#{id}", {"room[name]" => "Crew", "user_ids[]" => "1"}, as: ada)
      tabs.each { |tab| expect(tab.wait { tab.frames.count { |frame| frame["type"] == "reject_subscription" } == 3 }).to be_truthy }
      say(id, "<p>without Eve</p>", as: ada)
      tabs.each { |tab| expect(tab.wait(0.3) { |frame| frame["message"].to_s.include?("without Eve") }).to be_nil }
      tabs.each { |tab| expect(tab.closed).to be_nil }
      delete("/rooms/#{id}", as: ada)
    end

    # One query answers for every listener, so each must still get only what its session may.
    it "checks each listener of a delivery on its own" do
      # Two sessions of Ada's and one of Eve's, on both workers.
      tabs = [ada, sign_in("ada"), sign_in("eve")].map { |cookie| on_each_worker(cookie) }
      unread = nil
      tabs.flatten.each do |tab|
        unread = tab.join("UnreadRoomsChannel")
        tab.join("RoomMessagesChannel", signed_stream_name: stream(ada, LOBBY))
      end
      Server.db[:memberships].where(room_id: 2, user_id: 2).update(involvement: "invisible")
      say(LOBBY, "<p>quiet for Eve</p>", as: ada)
      tabs.flatten.each { |tab| arrives(tab, "append", "messages_room_2", "quiet for Eve") }
      tabs.first(2).flatten.each { |tab| expect(tab.message(unread) { |message| message["roomId"] == LOBBY }).to be_truthy }
      tabs.last.each { |tab| expect(tab.message(unread, 0.3) { true }).to be_nil }

      Server.db[:memberships].where(room_id: 2, user_id: 2).delete
      tabs.first.each(&:close)
      tabs[1].each { |tab| tab.frames.clear }
      say(LOBBY, "<p>gone for Eve</p>", as: ada)
      tabs[1].each { |tab| arrives(tab, "append", "messages_room_2", "gone for Eve") }
      tabs.last.each { |tab| expect(tab.wait(0.3) { |frame| frame["message"].to_s.include?("gone for Eve") }).to be_nil }
    ensure
      Server.db[:memberships].where(room_id: 2, user_id: 2).delete
      Server.insert(:memberships, room_id: 2, user_id: 2)
    end

    # Nobody announces this removal, so only the check before each delivery can stop it.
    it "checks membership again on delivery" do
      eve = sign_in("eve")
      tab = connect(eve)
      tab.join("RoomMessagesChannel", signed_stream_name: stream(eve, LOBBY))
      typing = tab.join("TypingNotificationsChannel", room_id: LOBBY)
      Server.db[:memberships].where(room_id: 2, user_id: 2).delete
      say(LOBBY, "<p>after removal</p>", as: ada)
      adas = connect(ada)
      adas.perform(adas.join("TypingNotificationsChannel", room_id: LOBBY), "start")
      expect(tab.message(typing, 0.3) { true }).to be_nil
      expect(tab.frames.any? { |frame| frame["message"].to_s.include?("after removal") }).to be_falsey
    ensure
      Server.insert(:memberships, room_id: 2, user_id: 2)
    end

    it "closes only the sockets of a session that signs out" do
      leaving = sign_in("ada")
      tabs = on_each_worker(leaving)
      other = connect(ada)
      (tabs + [other]).each { |tab| expect(tab.wait_type("welcome")).to be_truthy }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      delete("/session", as: leaving)
      tabs.each do |tab|
        expect(tab.wait_type("disconnect")["reconnect"]).to eq(false)
        expect(tab.wait_closed).to eq(1000)
      end
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to(be < 2)
      other.join("HeartbeatChannel")
    end

    it "disconnects deactivated people" do
      id = person("zoe")
      tab = connect(sign_in("zoe"))
      expect(tab.wait_type("welcome")).to be_truthy
      Server.db[:users].where(id: id).update(status: 2)
      expect(tab.wait_type("disconnect", 5)).to be_truthy
    ensure
      Server.db[:sessions].where(user_id: id).delete
      Server.db[:users].where(id: id).delete
    end

    it "disconnects a banned person and removes their messages from open pages" do
      chief = admin
      id = person("spammer")
      Server.insert(:memberships, room_id: LOBBY, user_id: id)
      spammer = sign_in("spammer")
      message = say(LOBBY, "<p>spam</p>", as: spammer)
      theirs = on_each_worker(spammer)
      reader = connect(ada)
      lobby = reader.join("RoomMessagesChannel", signed_stream_name: stream(ada, LOBBY))
      expect(post("/users/#{id}/ban", as: chief).code).to eq("303")
      theirs.each { |tab| expect(tab.wait_type("disconnect", 1)).to be_truthy }
      expect(reader.message(lobby) { |html| html.include?("remove") && html.include?("message_#{message}") }).to be_truthy
    end

    it "disconnects at once after a new password or a deactivation" do
      chief = admin
      id = person("mover")
      here = sign_in("mover")
      kept = connect(here)
      others = on_each_worker(sign_in("mover"))
      res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD}, as: here)
      expect(res.code).to eq("303")
      # Every socket closes, as Rails' reconnecting disconnect; the browser that changed it comes back in its new session.
      (others + [kept]).each { |tab| expect(tab.wait_type("disconnect", 1)).to be_truthy }
      kept = connect(res["set-cookie"].split(";").first)
      kept.join("HeartbeatChannel")
      expect(delete("/account/users/#{id}", as: chief).code).to eq("303")
      expect(kept.wait_type("disconnect", 1)).to be_truthy
    end
  end
end
