# frozen_string_literal: true

require "test_helper"

class CableTest < CampfireTest
  def setup
    @clients = []
    @ada = sign_in("ada")
  end

  def teardown = @clients.each(&:close)

  def test_speaks_the_action_cable_protocol
    tab = connect(@ada)
    assert tab.wait_type("welcome")
    assert_equal "actioncable-v1-json", tab.protocol
    assert tab.wait_type("ping", 4)
  end

  def test_confirms_the_heartbeat_the_composer_waits_for
    tab = connect(@ada)
    identifier = tab.command("subscribe", "HeartbeatChannel")
    assert_equal identifier, tab.wait_type("confirm_subscription")["identifier"]
  end

  def test_rejects_a_room_the_user_is_not_in
    tab = connect(sign_in("eve"))
    identifier = tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: stream(@ada))
    assert_equal identifier, tab.wait_type("reject_subscription")["identifier"]
    say(1, "<p>not for Eve</p>", as: @ada)
    assert_nil tab.wait(0.5) { |frame| frame["message"].to_s.include?("not for Eve") }
  end

  def test_rejects_a_stream_name_the_app_did_not_sign
    tab = connect(@ada)
    name = stream(@ada)
    [name.sub("--", "--0"), "room:1:messages", nil].each do |forged|
      identifier = tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: forged)
      assert tab.wait { |frame| frame["type"] == "reject_subscription" && frame["identifier"] == identifier }
    end
  end

  def test_delivers_long_messages_to_every_tab_on_both_workers
    tabs = on_each_worker(@ada) + on_each_worker(@ada)
    name = stream(@ada)
    tabs.each { |tab| tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: name) }
    tabs.each { |tab| assert tab.wait_type("confirm_subscription") }
    id = say(1, "<p>#{"long " * 900}</p>", as: @ada)
    frames = tabs.map { |tab| tab.wait { |frame| frame["message"].to_s.include?(%(id="message_#{id}")) } }
    assert frames.all?
    assert_operator frames.first["message"].bytesize, :>, 2000
  end

  def test_open_pages_see_edits_boosts_and_deletions
    tab = connect(@ada)
    tab.command("subscribe", "RoomMessagesChannel", signed_stream_name: stream(@ada))
    assert tab.wait_type("confirm_subscription")
    id = say(1, "<p>first</p>", as: @ada)
    arrives(tab, "append", "messages_room_1", "first")
    patch("/messages/#{id}", {"message[body]" => "<p>second</p>"}, as: @ada)
    arrives(tab, "replace", "presentation_message_#{id}", "second")
    post("/messages/#{id}/boosts", {"boost[content]" => "nice"}, as: @ada)
    boost = arrives(tab, "append", "boosts_message_#{id}", "nice")[/id="boost_(\d+)"/, 1]
    delete("/messages/#{id}/boosts/#{boost}", as: @ada)
    arrives(tab, "remove", "boost_#{boost}")
    delete("/messages/#{id}", as: @ada)
    arrives(tab, "remove", "message_#{id}")
  end

  def test_refuses_another_site
    assert_equal "403", get("/cable", as: @ada, origin: "https://evil.example").code
    assert connect(@ada, origin: "https://evil.example").wait_closed
    assert connect(@ada, origin: "http://127.0.0.1:#{Server.port}").wait_type("welcome")
  end

  def test_damaged_commands_never_take_the_worker_down
    ["nonsense", "[1]", "x" * 17_000].each do |text|
      tab = connect(@ada)
      assert tab.wait_type("welcome")
      tab.send_text(text)
      assert_kind_of Integer, tab.wait_closed, text[0, 20]
    end
    tab = connect(@ada)
    ["[]", "7", "{}", '{"channel":7}', '{"channel":"NoChannel"}', '{"channel":"PresenceChannel","room_id":"1x2"}', '{"channel":"RoomChannel","room_id":[1]}'].each do |identifier|
      tab.send_text(JSON.generate({command: "subscribe", identifier: identifier}))
      assert tab.wait { |frame| frame["type"] == "reject_subscription" && frame["identifier"] == identifier }, identifier
    end
    tab.perform("unknown", "present")
    tab.send_text(JSON.generate({command: 4, identifier: nil}))
    tab.join("HeartbeatChannel")
  end

  def test_limits_subscriptions_per_socket
    tab = connect(@ada)
    32.times { |index| tab.join("HeartbeatChannel", index: index) }
    tab.command("subscribe", "HeartbeatChannel", index: 33)
    assert tab.wait_type("reject_subscription")
  end

  def test_rooms_of_others_are_refused_on_every_channel
    tab = connect(sign_in("eve"))
    %w[RoomChannel PresenceChannel TypingNotificationsChannel].each do |channel|
      tab.command("subscribe", channel, room_id: PRIVATE)
    end
    assert tab.wait { tab.frames.count { |frame| frame["type"] == "reject_subscription" } == 3 }
    sidebar = get("/users/me/sidebar", as: @ada).body[/signed-stream-name="([^"]+)"/, 1]
    tab.join("Turbo::StreamsChannel", signed_stream_name: sidebar) # "rooms" is everyone's
    own = get("/users/me/sidebar", as: @ada).body.scan(/signed-stream-name="([^"]+)"/).flatten.last
    identifier = tab.command("subscribe", "Turbo::StreamsChannel", signed_stream_name: own)
    assert tab.wait { |frame| frame["type"] == "reject_subscription" && frame["identifier"] == identifier }
  end

  def test_typing_reaches_the_room_on_both_workers
    tabs = on_each_worker(sign_in("eve"))
    ids = tabs.map { |tab| tab.join("TypingNotificationsChannel", room_id: LOBBY) }
    ada = connect(@ada)
    typing = ada.join("TypingNotificationsChannel", room_id: LOBBY)
    %w[start stop].each do |action|
      ada.perform(typing, action)
      tabs.zip(ids) do |tab, id|
        assert_equal({"id" => 1, "name" => "Ada"}, tab.message(id) { |message| message["action"] == action }["user"])
      end
    end
    ada.perform(typing, "shout")
    assert_nil tabs.first.message(ids.first, 0.3) { |message| message["action"] == "shout" }
  end

  def test_unread_and_read_rooms
    eve = sign_in("eve")
    tabs = on_each_worker(eve)
    unread = tabs.map { |tab| tab.join("UnreadRoomsChannel") }
    read = tabs.map { |tab| tab.join("ReadRoomsChannel") }
    say(LOBBY, "<p>unread</p>", as: @ada)
    ats = tabs.zip(unread).map { |tab, id| tab.message(id) { |message| message["roomId"] == LOBBY }["at"] }
    assert_equal 1, ats.uniq.size
    refute_nil place(2)["unread_at"]

    # Opening the room in one tab reads it in all.
    here = tabs.first.join("PresenceChannel", room_id: LOBBY)
    tabs.zip(read) do |tab, id|
      assert_operator tab.message(id) { |message| message["room_id"] == LOBBY }["at"], :>=, ats.first
    end
    assert_nil place(2)["unread_at"]
    say(LOBBY, "<p>seen</p>", as: @ada)
    assert_nil place(2)["unread_at"]

    say(PRIVATE, "<p>not Eve's</p>", as: @ada)
    assert_nil tabs.first.message(unread.first, 0.3) { |message| message["roomId"] == PRIVATE }
    tabs.first.leave(here)
    wait_until { place(2)["connections"].zero? }
    say(LOBBY, "<p>missed</p>", as: @ada)
    refute_nil place(2)["unread_at"]
  end

  def test_presence_counts_tabs_and_forgets_them
    first, second = on_each_worker(@ada)
    here = first.join("PresenceChannel", room_id: LOBBY)
    second.join("PresenceChannel", room_id: LOBBY)
    wait_until { place(1)["connections"] == 2 }
    first.perform(here, "present") # already counted
    first.perform(here, "refresh")
    first.perform(here, "absent")
    first.perform(here, "absent")
    wait_until { place(1)["connections"] == 1 }
    refute_nil place(1)["connected_at"]
    first.perform(here, "present")
    wait_until { place(1)["connections"] == 2 }

    # Closing a tab without a word counts it out.
    first.close
    second.close
    wait_until { place(1)["connections"].zero? }
    assert_nil place(1)["connected_at"]
  end

  def test_a_count_left_by_a_lost_worker_expires
    Server.db.execute("UPDATE memberships SET connections = 7, connected_at = '2026-01-01 00:00:00.000000' WHERE room_id = 2 AND user_id = 1")
    say(LOBBY, "<p>while away</p>", as: sign_in("eve"))
    refute_nil place(1)["unread_at"]
    tab = connect(@ada)
    tab.join("PresenceChannel", room_id: LOBBY)
    assert_equal 1, place(1)["connections"]
  end

  def test_the_sidebar_follows_room_changes
    eve = sign_in("eve")
    streams = get("/users/me/sidebar", as: eve).body.scan(/signed-stream-name="([^"]+)"/).flatten
    assert_equal 2, streams.size
    tabs = on_each_worker(eve)
    tabs.each { |tab| streams.each { |name| tab.join("Turbo::StreamsChannel", signed_stream_name: name) } }

    id = post("/rooms/closeds", {"room[name]" => "Plans", "user_ids[]" => "2"}, as: @ada)["location"][/\d+/].to_i
    tabs.each { |tab| arrives(tab, "prepend", "shared_rooms", "Plans") }
    patch("/rooms/closeds/#{id}", [["room[name]", "Big plans"], ["user_ids[]", 1], ["user_ids[]", 2]], as: @ada)
    tabs.each { |tab| assert tab.wait { |frame| frame["message"].to_s.include?("Big plans") } }
    put("/rooms/#{id}/involvement", {"involvement" => "invisible"}, as: eve)
    tabs.each { |tab| arrives(tab, "remove", "list_room_#{id}") }
    tabs.each { |tab| tab.frames.clear }
    put("/rooms/#{id}/involvement", {"involvement" => "everything"}, as: eve)
    tabs.each { |tab| arrives(tab, "prepend", "shared_rooms", "Big plans") }
    tabs.each { |tab| tab.frames.clear }
    delete("/rooms/#{id}", as: @ada)
    tabs.each { |tab| arrives(tab, "remove", "list_room_#{id}") }

    kim = person("kim")
    ping = post("/rooms/directs", [["user_ids[]", 2], ["user_ids[]", kim]], as: @ada)["location"][/\d+/].to_i
    tabs.each { |tab| assert_includes arrives(tab, "prepend", "direct_rooms"), "list_room_#{ping}" }
  ensure
    delete("/rooms/directs/#{ping}", as: @ada) if ping
    Server.db.execute("DELETE FROM users WHERE id = ?", [kim]) if kim
  end

  def test_a_private_room_stays_out_of_other_sidebars
    tab = connect(sign_in("eve"))
    name = get("/users/me/sidebar", as: @ada).body[/signed-stream-name="([^"]+)"/, 1]
    tab.join("Turbo::StreamsChannel", signed_stream_name: name)
    id = post("/rooms/closeds", {"room[name]" => "Surprise party", "user_ids[]" => "1"}, as: @ada)["location"][/\d+/].to_i
    arrives(tab, "remove", "list_room_#{id}")
    refute tab.frames.any? { |frame| frame["message"].to_s.include?("Surprise") }
    delete("/rooms/#{id}", as: @ada)
  end

  def test_removed_people_stop_hearing_the_room_at_once
    id = post("/rooms/closeds", {"room[name]" => "Crew", "user_ids[]" => "2"}, as: @ada)["location"][/\d+/].to_i
    eve = sign_in("eve")
    name = stream(eve, id)
    tabs = on_each_worker(eve)
    tabs.each do |tab|
      tab.join("RoomMessagesChannel", signed_stream_name: name)
      tab.join("PresenceChannel", room_id: id)
      tab.join("TypingNotificationsChannel", room_id: id)
      tab.join("HeartbeatChannel")
    end
    patch("/rooms/closeds/#{id}", {"room[name]" => "Crew", "user_ids[]" => "1"}, as: @ada)
    tabs.each { |tab| assert tab.wait { tab.frames.count { |frame| frame["type"] == "reject_subscription" } == 3 } }
    say(id, "<p>without Eve</p>", as: @ada)
    tabs.each { |tab| assert_nil tab.wait(0.3) { |frame| frame["message"].to_s.include?("without Eve") } }
    tabs.each { |tab| assert_nil tab.closed }
    delete("/rooms/#{id}", as: @ada)
  end

  # Nobody announces this removal, so only the check before each delivery can stop it.
  def test_membership_is_checked_again_on_delivery
    eve = sign_in("eve")
    tab = connect(eve)
    tab.join("RoomMessagesChannel", signed_stream_name: stream(eve, LOBBY))
    typing = tab.join("TypingNotificationsChannel", room_id: LOBBY)
    Server.db.execute("DELETE FROM memberships WHERE room_id = 2 AND user_id = 2")
    say(LOBBY, "<p>after removal</p>", as: @ada)
    ada = connect(@ada)
    ada.perform(ada.join("TypingNotificationsChannel", room_id: LOBBY), "start")
    assert_nil tab.message(typing, 0.3) { true }
    refute tab.frames.any? { |frame| frame["message"].to_s.include?("after removal") }
  ensure
    Server.insert(:memberships, room_id: 2, user_id: 2)
  end

  def test_signing_out_ends_only_that_sessions_sockets
    leaving = sign_in("ada")
    tabs = on_each_worker(leaving)
    other = connect(@ada)
    (tabs + [other]).each { |tab| assert tab.wait_type("welcome") }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    delete("/session", as: leaving)
    tabs.each do |tab|
      assert_equal false, tab.wait_type("disconnect")["reconnect"]
      assert_equal 1000, tab.wait_closed
    end
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
    other.join("HeartbeatChannel")
  end

  def test_deactivated_people_are_disconnected
    id = person("zoe")
    tab = connect(sign_in("zoe"))
    assert tab.wait_type("welcome")
    Server.db.execute("UPDATE users SET status = 2 WHERE id = ?", [id])
    assert tab.wait_type("disconnect", 5)
  ensure
    Server.db.execute("DELETE FROM sessions WHERE user_id = ?", [id])
    Server.db.execute("DELETE FROM users WHERE id = ?", [id])
  end

  def test_a_ban_disconnects_and_removes_messages_from_open_pages
    chief = admin
    id = person("spammer")
    Server.insert(:memberships, room_id: LOBBY, user_id: id)
    spammer = sign_in("spammer")
    message = say(LOBBY, "<p>spam</p>", as: spammer)
    theirs = on_each_worker(spammer)
    reader = connect(@ada)
    lobby = reader.join("RoomMessagesChannel", signed_stream_name: stream(@ada, LOBBY))
    assert_equal "303", post("/users/#{id}/ban", as: chief).code
    theirs.each { |tab| assert tab.wait_type("disconnect", 1) }
    assert reader.message(lobby) { |html| html.include?("remove") && html.include?("message_#{message}") }
  end

  def test_a_new_password_or_deactivation_disconnects_at_once
    chief = admin
    id = person("mover")
    here = sign_in("mover")
    kept = connect(here)
    others = on_each_worker(sign_in("mover"))
    res = patch("/users/me/profile", {"user[password]" => "a new password", "user[password_challenge]" => Server::PASSWORD}, as: here)
    assert_equal "303", res.code
    # Every socket closes, as Rails' reconnecting disconnect; the browser that changed it comes back in its new session.
    (others + [kept]).each { |tab| assert tab.wait_type("disconnect", 1) }
    kept = connect(res["set-cookie"].split(";").first)
    kept.join("HeartbeatChannel")
    assert_equal "303", delete("/account/users/#{id}", as: chief).code
    assert kept.wait_type("disconnect", 1)
  end

  def test_a_tab_catches_up_after_losing_its_socket
    tab = connect(@ada)
    tab.join("RoomMessagesChannel", signed_stream_name: stream(@ada))
    since = (Time.now.to_f * 1000).to_i
    tab.close
    id = say(PRIVATE, "<p>while offline</p>", as: @ada)
    missed = get("/rooms/1/refresh?since=#{since}", as: @ada).body
    assert_includes missed, %(id="message_#{id}")
  end

  private

  def admin
    name = "chief#{rand(1 << 40)}"
    person(name, role: 1)
    sign_in(name)
  end

  def arrives(tab, action, target, text = "")
    frame = tab.wait { |found| found["message"].to_s.include?(%(action="#{action}" target="#{target}")) }
    assert frame, "no #{action} of #{target}"
    assert_includes frame["message"], text
    frame["message"]
  end

  # The signed name a room's page subscribes with.
  def stream(cookie, room = PRIVATE) = get("/rooms/#{room}", as: cookie).body[/channel="RoomMessagesChannel" signed-stream-name="([^"]+)"/, 1]

  def connect(cookie, **options) = CableClient.new(Server.port, cookie, **options).tap { |tab| @clients << tab }

  # One tab per worker: with one paused, the other accepts.
  def on_each_worker(cookie)
    workers = Server.workers
    assert_equal 2, workers.size
    workers.map do |paused|
      # Paused while it held the write lock, it would stall the other worker past the welcome.
      Server.db.transaction(:immediate) { Process.kill("STOP", paused.to_i) }
      connect(cookie).tap { |tab| assert tab.wait_type("welcome") }
    ensure
      Process.kill("CONT", paused.to_i)
    end
  end

  # A person's membership of the lobby.
  def place(user)
    row = Server.db.execute("SELECT connections, connected_at, unread_at FROM memberships WHERE room_id = 2 AND user_id = ?", [user]).first
    %w[connections connected_at unread_at].zip(row).to_h
  end

  def wait_until
    100.times { yield ? (return pass) : sleep(0.05) }
    flunk "never happened"
  end
end
