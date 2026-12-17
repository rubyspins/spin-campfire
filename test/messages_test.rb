# frozen_string_literal: true

require "test_helper"

class MessagesTest < CampfireTest
  def setup
    @ada = sign_in("ada")
    @eve = sign_in("eve")
  end

  def test_posting_returns_a_turbo_stream_and_shows_in_the_room
    res = post("/rooms/1/messages", {"message[body]" => "<p>Hello 猫</p>"}, as: @ada)
    assert_match %r{\Atext/vnd\.turbo-stream\.html}, res["content-type"]
    assert_includes res.body, %(action="append" target="messages_room_1")
    assert_includes get("/rooms/1", as: @ada).body, "Hello 猫"
  end

  def test_removes_unsafe_markup
    body = %(<p onclick="x()">ok <script>alert(1)</script><a href="javascript:x">link</a><strong>bold</strong></p>)
    id = say(1, body, as: @ada)
    html = stored(id)
    assert_includes html, "<strong>bold</strong>"
    %w[script javascript onclick alert].each { |unsafe| refute_includes html, unsafe }
  end

  def test_refuses_empty_oversized_and_badly_encoded_messages
    assert_equal "422", post("/rooms/1/messages", {"message[body]" => "<p> </p>"}, as: @ada).code
    assert_equal "422", post("/rooms/1/messages", {"message[body]" => "a" * 100_001}, as: @ada).code
    assert_equal "422", post("/rooms/1/messages", {"message[body]" => "\xFF"}, as: @ada).code
  end

  def test_many_people_can_post_at_once
    ids = Array.new(8) { |i| Thread.new { Array.new(10) { |j| say(2, "<p>#{i}.#{j}</p>", as: i.even? ? @ada : @eve) } } }.flat_map(&:value)
    assert_equal 80, ids.uniq.length
  end

  def test_refresh_returns_what_a_page_missed
    old = say(1, "<p>before</p>", as: @ada)
    sleep 0.01
    since = (Time.now.to_f * 1000).to_i
    sleep 0.01
    fresh = say(1, "<p>missed</p>", as: @ada)
    Server.db.execute("UPDATE messages SET updated_at = (SELECT updated_at FROM messages WHERE id = ?) WHERE id = ?", [fresh, old])
    body = get("/rooms/1/refresh?since=#{since}", as: @ada).body
    assert_match(/action="append" target="messages_room_1".*id="message_#{fresh}"/m, body)
    assert_includes body, %(action="replace" target="message_#{old}")
    assert_empty get("/rooms/1/refresh?since=#{since + 60_000}", as: @ada).body
    assert_equal "404", get("/rooms/1/refresh?since=0", as: @eve).code
  end

  def test_only_members_can_post
    assert_equal "404", post("/rooms/1/messages", {"message[body]" => "hi"}, as: @eve).code
  end

  def test_posting_marks_disconnected_members_unread
    say(2, "<p>unread</p>", as: @ada)
    unread = Server.db.execute("SELECT unread_at FROM memberships WHERE room_id = 2 AND user_id = 2").flatten.first
    refute_nil unread
  end

  def test_search_stems_words_and_takes_operators_literally
    id = say(1, "<p>salt AND pepper</p>", as: @ada)
    assert_includes get("/searches?q=peppers+AND", as: @ada).body, %(id="message_#{id}")
    assert_equal "200", get("/searches?q=%22+OR+%28", as: @ada).code
  end

  def test_search_hides_rooms_the_user_is_not_in
    id = say(1, "<p>confidential</p>", as: @ada)
    refute_includes get("/searches?q=confidential", as: @eve).body, %(id="message_#{id}")
  end

  private

  def stored(id) = Server.db.execute("SELECT body FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = ?", [id]).flatten.first
end
