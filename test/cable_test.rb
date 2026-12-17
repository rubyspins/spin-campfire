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
    # With one worker paused, the other accepts every new tab.
    workers = Server.workers
    assert_equal 2, workers.size
    tabs = workers.flat_map do |paused|
      Process.kill("STOP", paused.to_i)
      Array.new(3) { connect(@ada) }.each { |tab| assert tab.wait_type("welcome") }
    ensure
      Process.kill("CONT", paused.to_i)
    end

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

  private

  def arrives(tab, action, target, text = "")
    frame = tab.wait { |found| found["message"].to_s.include?(%(action="#{action}" target="#{target}")) }
    assert frame, "no #{action} of #{target}"
    assert_includes frame["message"], text
    frame["message"]
  end

  # The signed name room 1's page subscribes with.
  def stream(cookie) = get("/rooms/1", as: cookie).body[/channel="RoomMessagesChannel" signed-stream-name="([^"]+)"/, 1]

  def connect(cookie) = CableClient.new(Server.port, cookie).tap { |tab| @clients << tab }
end
