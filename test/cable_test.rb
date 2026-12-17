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

  def test_rejects_a_room_the_user_is_not_in
    tab = connect(sign_in("eve"))
    identifier = tab.command("subscribe", "RoomMessagesChannel", room_id: 1)
    assert_equal identifier, tab.wait_type("reject_subscription")["identifier"]
    say(1, "<p>not for Eve</p>", as: @ada)
    assert_nil tab.wait(0.5) { |frame| frame["message"].to_s.include?("not for Eve") }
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

    tabs.each { |tab| tab.command("subscribe", "RoomMessagesChannel", room_id: 1) }
    tabs.each { |tab| assert tab.wait_type("confirm_subscription") }
    id = say(1, "<p>#{"long " * 900}</p>", as: @ada)
    frames = tabs.map { |tab| tab.wait { |frame| frame["message"].to_s.include?(%(id="message_#{id}")) } }
    assert frames.all?
    assert_operator frames.first["message"].bytesize, :>, 2000
  end

  private

  def connect(cookie) = CableClient.new(Server.port, cookie).tap { |tab| @clients << tab }
end
