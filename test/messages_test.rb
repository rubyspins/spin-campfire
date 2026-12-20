# frozen_string_literal: true

require "json"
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

  def test_pages_through_messages_with_equal_times
    room = Server.insert(:rooms, name: "Long", type: "Rooms::Closed", creator_id: 1)
    Server.insert(:memberships, room_id: room, user_id: 1)
    ids = Array.new(95) { |n| Server.insert(:messages, room_id: room, creator_id: 1, client_message_id: "long-#{n}") }
    url = "/rooms/#{room}/messages"
    assert_equal ids.last(40), listed(get(url, as: @ada))
    assert_equal ids[15, 40], listed(get("#{url}?before=#{ids[55]}", as: @ada))
    assert_equal ids.first(15), listed(get("#{url}?before=#{ids[15]}", as: @ada))
    assert_equal ids[56, 39], listed(get("#{url}?after=#{ids[55]}", as: @ada))
    assert_equal "204", get("#{url}?before=#{ids.first}", as: @ada).code
    assert_equal "204", get("#{url}?after=#{ids.last}", as: @ada).code
    assert_equal "404", get("#{url}?before=999999", as: @ada).code
    assert_equal "404", get(url, as: @eve).code
    assert_equal ids[10, 81], listed(get("/rooms/#{room}/@#{ids[50]}", as: @ada))
    assert_equal ids.last(40), listed(get("/rooms/#{room}/@999999", as: @ada))
    assert_equal "404", get("/rooms/#{room}/x#{ids[50]}", as: @ada).code
  end

  def test_unchanged_pages_are_not_sent_again
    id = say(2, "<p>etag</p>", as: @ada)
    ["/rooms/2", "/rooms/2/messages"].each do |path|
      tag = get(path, as: @ada)["etag"]
      again = get(path, as: @ada, if_none_match: tag)
      assert_equal ["304", nil], [again.code, again.body]
      patch("/messages/#{id}", {"message[body]" => "<p>etag #{path}</p>"}, as: @ada)
      assert_equal "200", get(path, as: @ada, if_none_match: tag).code
    end
  end

  def test_editing_changes_the_page_and_the_search
    id = say(2, "<p>aardvark</p>", as: @ada)
    assert_includes get("/rooms/2/messages/#{id}/edit", as: @ada).body, "lexxy-editor"
    res = patch("/rooms/2/messages/#{id}", {"message[body]" => "<p>buffalo<script>x</script></p>"}, as: @ada)
    assert_equal ["303", "/rooms/2/messages/#{id}"], [res.code, res["location"]]
    assert_equal "<p>buffalo</p>", stored(id)
    refute_includes found("aardvark"), id
    assert_includes found("buffalo"), id
    frame = get("/messages/#{id}", as: @eve, turbo_frame: "edit_message_#{id}").body
    assert_includes frame, "buffalo"
    refute_includes frame, "<html>"
    assert_equal "422", patch("/messages/#{id}", {"message[body]" => " "}, as: @ada).code
  end

  def test_deleting_removes_the_message_everywhere
    id = say(2, "<p>wombat</p>", as: @ada)
    post("/messages/#{id}/boosts", {"boost[content]" => "ok"}, as: @eve)
    assert_includes delete("/messages/#{id}", as: @ada).body, %(action="remove" target="message_#{id}")
    assert_equal "404", get("/messages/#{id}", as: @ada).code
    refute_includes found("wombat"), id
    assert_nil stored(id)
    assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM boosts WHERE message_id = ?", [id]).flatten
  end

  def test_plain_forms_edit_and_delete
    id = say(2, "<p>walrus</p>", as: @ada)
    assert_equal "303", post("/messages/#{id}", {"_method" => "patch", "message[body]" => "<p>narwhal</p>"}, as: @ada).code
    assert_includes get("/rooms/2", as: @ada).body, "narwhal"
    assert_equal "403", post("/messages/#{id}", {"_method" => "delete"}, as: @eve).code
    post("/messages/#{id}", {"_method" => "delete"}, as: @ada)
    refute_includes get("/rooms/2", as: @ada).body, "narwhal"
    assert_equal "405", post("/messages/#{id}", {"_method" => "\xFF"}, as: @ada).code
    assert_equal "200", get("/up").code
  end

  def test_only_the_author_or_an_administrator_changes_a_message
    id = say(2, "<p>mine</p>", as: @ada)
    assert_equal "403", get("/messages/#{id}/edit", as: @eve).code
    assert_equal "403", patch("/messages/#{id}", {"message[body]" => "theirs"}, as: @eve).code
    assert_equal "403", delete("/messages/#{id}", as: @eve).code
    boss = person("boss", role: 1)
    Server.insert(:memberships, room_id: 2, user_id: boss)
    assert_equal "303", patch("/messages/#{id}", {"message[body]" => "<p>moderated</p>"}, as: sign_in("boss")).code
    hidden = say(1, "<p>hidden</p>", as: @ada)
    ["/messages/#{hidden}", "/rooms/2/messages/#{hidden}", "/messages/#{hidden}/boosts", "/messages/#{hidden}/edit"].each do |path|
      assert_equal "404", get(path, as: @eve).code
    end
    assert_equal "404", get("/rooms/2/messages/#{hidden}", as: @ada).code
    assert_equal "404", delete("/messages/#{hidden}", as: @eve).code
  end

  def test_boosts
    id = say(2, "<p>boost me</p>", as: @ada)
    assert_includes get("/messages/#{id}/boosts/new", as: @eve).body, "boost[content]"
    res = post("/messages/#{id}/boosts", {"boost[content]" => "猫" * 16}, as: @eve)
    assert_equal ["303", "/messages/#{id}/boosts"], [res.code, res["location"]]
    assert_equal "422", post("/messages/#{id}/boosts", {"boost[content]" => "猫" * 17}, as: @eve).code
    assert_equal "422", post("/messages/#{id}/boosts", {"boost[content]" => "  "}, as: @eve).code
    body = get("/messages/#{id}/boosts", as: @ada, turbo_frame: "boosts").body
    assert_includes body, "猫" * 16
    boost = body[/id="boost_(\d+)"/, 1]
    assert_equal "403", delete("/messages/#{id}/boosts/#{boost}", as: @ada).code
    other = say(2, "<p>other</p>", as: @ada)
    assert_equal "404", delete("/messages/#{other}/boosts/#{boost}", as: @eve).code
    assert_includes delete("/messages/#{id}/boosts/#{boost}", as: @eve).body, %(target="boost_#{boost}")
    refute_includes get("/messages/#{id}/boosts", as: @ada).body, "boost_#{boost}"
  end

  def test_mentions_are_searchable_and_shown
    prompt = get("/autocompletable/users?room_id=2&filter=ev", as: @ada).body
    refute_includes prompt, "Ada"
    sgid = prompt[/search="Eve" sgid="([^"]+)"/, 1]
    id = say(2, %(<p>ask <action-text-attachment sgid="#{sgid}" content-type="application/vnd.campfire.mention" content="<script>x</script>"></action-text-attachment></p>), as: @ada)
    assert_equal ["ask @Eve"], Server.db.execute("SELECT body FROM message_search_index WHERE rowid = ?", [id]).flatten
    page = get("/messages/#{id}", as: @ada).body
    assert_match(/class="mention".*Eve/m, page)
    refute_includes page, "<script>x"
    forged = say(2, %(<p>ask <action-text-attachment sgid="forged"></action-text-attachment></p>), as: @ada)
    assert_includes get("/messages/#{forged}", as: @ada).body, "Missing attachment"
  end

  # Signed by Rails 8 for user 2 (Eve) with SECRET_KEY_BASE "s" * 64, as a Rails database keeps them.
  RAILS_MENTION = "eyJfcmFpbHMiOnsiZGF0YSI6ImdpZDovL2NhbXBmaXJlL1VzZXIvMj9leHBpcmVzX2luIiwicHVyIjoiYXR0YWNoYWJsZSJ9fQ==--0b11a326dc309fab019a19b8539c2ea35cc3a6b9"
  # The same key's sgid for a room, which names no one to mention.
  RAILS_ROOM = "eyJfcmFpbHMiOnsiZGF0YSI6ImdpZDovL2NhbXBmaXJlL1Jvb20vMj9leHBpcmVzX2luIiwicHVyIjoiYXR0YWNoYWJsZSJ9fQ==--2ec8bb93a39c875f832119d7f336bbf14634d00a"

  def test_mentions_read_and_write_the_rails_form
    prompt = get("/autocompletable/users?room_id=2&filter=ev", as: @ada).body
    assert_equal RAILS_MENTION, prompt[/search="Eve" sgid="([^"]+)"/, 1]
    # Rails shows a person's mention whatever its signature, and reads the Marshal form Rails 7 wrote.
    marshaled = [{"_rails" => {"message" => [Marshal.dump("gid://campfire/User/2")].pack("m0"), "exp" => nil, "pur" => "attachable"}}.to_json].pack("m0")
    [RAILS_MENTION, RAILS_MENTION.sub("--0", "--1"), "#{marshaled}--#{"0" * 40}"].each do |sgid|
      id = say(2, %(<p>ask <action-text-attachment sgid="#{sgid}" content-type="application/vnd.campfire.mention"></action-text-attachment></p>), as: @ada)
      assert_match(/class="mention".*Eve/m, get("/messages/#{id}", as: @ada).body, sgid)
    end
    room = say(2, %(<p>ask <action-text-attachment sgid="#{RAILS_ROOM}"></action-text-attachment></p>), as: @ada)
    assert_includes get("/messages/#{room}", as: @ada).body, "Missing attachment"
    huge = [%({"_rails":{"data":"gid://campfire/User/#{2**63}","pur":"attachable"}})].pack("m0")
    huge_id = say(2, %(<p>ask <action-text-attachment sgid="#{huge}--0"></action-text-attachment></p>), as: @ada)
    assert_includes get("/messages/#{huge_id}", as: @ada).body, "Missing attachment"
  end

  def test_lists_people_to_mention
    people = JSON.parse(get("/autocompletable/users?query=AD&room_id=1", as: @ada, accept: "application/json").body)
    assert_equal [["Ada", 1]], people.map { |found| found.values_at("name", "value") }
    assert_empty JSON.parse(get("/autocompletable/users?query=eve&room_id=1", as: @ada, accept: "application/json").body)
    assert_empty JSON.parse(get("/autocompletable/users?query=%25", as: @ada, accept: "application/json").body)
    assert_equal "404", get("/autocompletable/users?room_id=1", as: @eve).code
  end

  def test_a_retry_does_not_post_twice
    form = {"message[body]" => "<p>once</p>", "message[client_message_id]" => "retry-1"}
    bodies = Array.new(6) { Thread.new { post("/rooms/2/messages", form, as: @ada).body } }.map(&:value)
    assert_equal 1, bodies.map { |body| body[/id="message_(\d+)"/, 1] }.uniq.length
    refute_equal bodies[0][/id="message_(\d+)"/, 1], post("/rooms/2/messages", form, as: @eve).body[/id="message_(\d+)"/, 1]
  end

  def test_new_post_and_retry_render_the_same_saved_message
    ["  Hello, world!  ", "https://example.org", "A &amp; B", "<p>Hello 猫</p>"].each_with_index do |body, n|
      form = {"message[body]" => body, "message[client_message_id]" => "saved-#{n}"}
      first = post("/rooms/2/messages", form, as: @ada)
      assert_equal "200", first.code
      retry_form = form.merge("message[body]" => "different")
      assert_equal first.body, post("/rooms/2/messages", retry_form, as: @ada).body
      assert_includes first.body, 'href="https://example.org"' if n == 1
    end
  end

  def test_plain_text_preserves_html_rules
    assert_equal "422", post("/rooms/2/messages", {"message[body]" => "   "}, as: @ada).code
    assert_equal "  hi  ", stored(say(2, "  hi  ", as: @ada))
    assert_equal "a &amp; b &lt; c &gt; d", stored(say(2, "a & b < c > d", as: @ada))
  end

  def test_more_unsafe_markup
    {
      %(<svg><a xlink:href="javascript:alert(1)"><text>x</text></a></svg><p>ok</p>) => "<p>ok</p>",
      %(<custom><custom><p>ok</p></custom></custom>) => "<p>ok</p>",
      %(<p style="color:red" data-controller="x">ok</p>) => "<p>ok</p>",
      %(<a href=" JaVaScRiPt:alert(1)">ok</a>) => %(<a rel="nofollow noopener noreferrer">ok</a>),
      %(<a href="data:text/html,x">ok</a>) => %(<a rel="nofollow noopener noreferrer">ok</a>),
      %(<a href="//evil.test">ok</a>) => %(<a rel="nofollow noopener noreferrer">ok</a>),
      %(<math><mi>x</mi></math><img src=x onerror=alert(1)><p>ok</p>) => "<p>ok</p>"
    }.each { |body, clean| assert_equal clean, stored(say(2, body, as: @ada)) }
  end

  def test_recent_searches
    id = person("finder")
    finder = sign_in("finder")
    res = post("/searches", {"q" => %(salt, "pepper" & more)}, as: finder)
    assert_equal ["303", "/searches?q=salt%20pepper%20more"], [res.code, res["location"]]
    12.times { |n| post("/searches", {"q" => "query #{n}"}, as: finder) }
    post("/searches", {"q" => "query 5"}, as: finder)
    recent = Server.db.execute("SELECT query FROM searches WHERE user_id = ? ORDER BY updated_at DESC", [id]).flatten
    assert_equal 10, recent.length
    assert_equal "query 5", recent.first
    assert_includes get("/searches", as: finder).body, "“query 11”"
    assert_equal "303", delete("/searches/clear", as: finder).code
    refute_includes get("/searches", as: finder).body, "“query 11”"
  end

  def test_search_hides_rooms_the_user_is_not_in
    id = say(1, "<p>confidential</p>", as: @ada)
    refute_includes get("/searches?q=confidential", as: @eve).body, %(id="message_#{id}")
  end

  # Rails Campfire lists the newest 100 matches by id since edaab3e, not by time (an imported
  # message can be older than its id).
  def test_search_lists_the_newest_matches_by_id
    first = say(2, "<p>chronology</p>", as: @ada)
    second = say(2, "<p>chronology</p>", as: @ada)
    Server.db.execute("UPDATE messages SET created_at = '2020-01-01 00:00:00' WHERE id = ?", [second])
    assert_equal [first, second], found("chronology")
  end

  private

  def listed(res) = res.body.scan(/<div id="message_(\d+)"/).flatten.map(&:to_i)
  def found(query) = listed(get("/searches?q=#{query}", as: @ada))

  def stored(id) = Server.db.execute("SELECT body FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = ?", [id]).flatten.first
end
