# frozen_string_literal: true

require "test_helper"
require "zlib"

class RoomsTest < CampfireTest
  def test_shows_a_room_to_its_members
    res = get("/rooms/#{PRIVATE}", as: sign_in("ada"))
    assert_equal "200", res.code
    assert_includes res.body, %(id="messages_room_1")
    # The frontend parses this one with new URL, which needs a full address.
    assert_includes res.body, %(data-messages-page-url-value="http://127.0.0.1:#{Server.port}/rooms/1/messages")
  end

  # Pages are kept by road/page_cache: gzipped for clients that take it, and dropped when
  # anything is saved, by this worker or another process.
  def test_kept_pages_are_gzipped_and_follow_new_messages
    ada = sign_in("ada")
    first = get("/rooms/2", as: ada, accept_encoding: "gzip")
    assert_equal ["gzip", true], [first["content-encoding"], first["vary"].include?("accept-encoding")]
    assert_includes Zlib.gunzip(first.body), %(id="messages_room_2")
    assert_equal first.body.b, get("/rooms/2", as: ada, accept_encoding: "gzip").body.b

    id = say(2, "<p>kept page</p>", as: ada)
    assert_includes Zlib.gunzip(get("/rooms/2", as: ada, accept_encoding: "gzip").body), %(id="message_#{id}")
    Server.db.execute("UPDATE action_text_rich_texts SET body = '<p>changed elsewhere</p>' WHERE record_type = 'Message' AND record_id = ?", [id])
    assert_includes get("/rooms/2", as: ada).body, "changed elsewhere"
  end

  def test_kept_pages_are_never_shared_between_people
    ada = sign_in("ada")
    eve = sign_in("eve")
    say(1, "<p>only for members</p>", as: ada)
    assert_includes get("/rooms/1", as: ada).body, "only for members"
    refute_includes get("/searches?q=members", as: eve).body, "only for members"
    assert_includes get("/searches?q=members", as: ada).body, "only for members"
  end

  def test_hides_a_room_from_everyone_else
    eve = sign_in("eve")
    [PRIVATE, 999].each do |id|
      res = get("/rooms/#{id}", as: eve)
      assert_equal ["302", "/"], [res.code, URI(res["location"]).path]
      flashed = res["set-cookie"].split(";").first
      assert_includes get("/rooms/#{LOBBY}", as: flashed).body, "Room not found or inaccessible"
    end
    refute_includes get("/rooms/#{LOBBY}", as: eve).body, "Room not found or inaccessible"
    assert_equal "404", get("/rooms/#{PRIVATE}/settings", as: eve).code
  end

  def test_opens_the_oldest_room_first
    room = Server.insert(:rooms, name: "Older", type: "Rooms::Open", creator_id: 1, created_at: "2020-01-01 00:00:00")
    Server.insert(:memberships, room_id: room, user_id: 2)
    assert_equal "/rooms/#{room}", URI(get("/", as: sign_in("eve"))["location"]).path
  ensure
    Server.db.execute("DELETE FROM memberships WHERE room_id = ?", [room])
    Server.db.execute("DELETE FROM rooms WHERE id = ?", [room])
  end

  def test_shows_a_message_whose_author_is_gone
    room = create("opens", "Orphans")
    Server.insert(:messages, room_id: room, creator_id: 999_999, client_message_id: "orphan")
    res = get("/rooms/#{room}", as: @eve)
    assert_equal "200", res.code
    assert_includes res.body, "Failed to load message content"
  ensure
    delete("/rooms/#{room}", as: @ada) if room # the orphan would fail the foreign key check
  end

  def test_missing_pages_show_rails_error_page_to_people_only
    eve = sign_in("eve")
    res = get("/no-such-page", as: eve, accept: "text/html")
    assert_equal "404", res.code
    assert_includes res.body, "We can’t find that (404)"
    refute_includes get("/no-such-page", as: eve).body.to_s, "<html"
    assert_includes get("/no-such-page", accept: "text/html").body, "We can’t find that (404)"
    assert_equal "/session/new", get("/rooms/#{LOBBY}", accept: "text/html")["location"]
    ["/rooms/#{LOBBY}/refresh", "/account/users", "/webmanifest"].each do |path|
      assert_equal "406", get(path, as: eve, accept: "text/html,application/xhtml+xml,*/*;q=0.8").code
    end
    assert_equal "200", get("/rooms/#{LOBBY}/refresh", as: eve, accept: "text/vnd.turbo-stream.html, text/html").code
    refute_includes get("/rooms/#{PRIVATE}/settings", as: eve, accept: "text/html", turbo_frame: "x").body.to_s, "<html"
  end

  def setup
    @ada = sign_in("ada")
    @eve = sign_in("eve")
  end

  def test_everyone_joins_an_open_room
    room = create("opens", "All hands")
    assert_equal Server.db.execute("SELECT id FROM users WHERE status = 0 ORDER BY id").flatten, members(room)
    assert_includes get("/rooms/#{room}", as: @eve).body, "All hands"
    assert_includes get("/users/me/sidebar", as: @eve).body, "list_room_#{room}"
  end

  def test_the_sidebar_is_a_page_unless_a_frame_asks
    page = get("/users/me/sidebar", as: @eve).body
    assert_match(/\A<!DOCTYPE html>.*<turbo-frame id="user_sidebar".*<\/html>\s*\z/m, page)
    frame = get("/users/me/sidebar", as: @eve, turbo_frame: "user_sidebar").body
    assert_match(/\A<turbo-frame id="user_sidebar"/, frame)
    refute_includes frame, "</html>"
  end

  def test_a_closed_room_has_its_creator_and_the_chosen_people
    gone = person("gone#{rand(10**9)}", status: 1)
    assert_equal [1, 2], members(create("closeds", "Chosen", 2, gone, 999))
    alone = create("closeds", "Alone")
    assert_equal [1], members(alone)
    assert_equal "302", get("/rooms/#{alone}", as: @eve).code
  end

  def test_a_removed_member_loses_the_room_at_once
    room = create("closeds", "Shrinking", 2)
    assert_equal "200", get("/rooms/#{room}", as: @eve).code
    assert_equal "/rooms/#{room}", patch("/rooms/closeds/#{room}", fields("Smaller", 1), as: @ada)["location"]
    assert_equal "302", get("/rooms/#{room}", as: @eve).code
    ["/rooms/#{room}/messages", "/rooms/#{room}/refresh"].each { |path| assert_equal "404", get(path, as: @eve).code }
    res = post("/rooms/#{room}/messages", {"message[body]" => "hi"}, as: @eve)
    assert_equal "404", res.code
    assert_includes res.body, "This room was deleted."
  end

  def test_a_shared_room_changes_type_and_keeps_settings
    room = create("closeds", "Growing")
    put("/rooms/#{room}/involvement", {"involvement" => "everything"}, as: @ada)
    assert_match %r{action="/rooms/opens/#{room}"}, get("/rooms/opens/#{room}/edit", as: @ada).body
    patch("/rooms/opens/#{room}", fields("Grown"), as: @ada)
    assert_includes members(room), 2
    assert_equal ["Grown", "Rooms::Open"], Server.db.execute("SELECT name, type FROM rooms WHERE id = ?", [room]).first
    assert_equal ["everything"], Server.db.execute("SELECT involvement FROM memberships WHERE room_id = ? AND user_id = 1", [room]).flatten
    page = get("/rooms/closeds/#{room}/edit", as: @ada).body
    assert_match(/value="1" checked/, page)
    assert_equal "/", patch("/rooms/closeds/#{room}", fields("Left", 2), as: @ada)["location"]
    assert_equal [2], members(room)
  end

  def test_a_room_always_keeps_someone
    room = create("closeds", "Kept")
    patch("/rooms/closeds/#{room}", fields("Kept"), as: @ada)
    assert_equal [1], members(room)
  end

  def test_only_the_creator_or_an_administrator_manages_a_room
    room = create("closeds", "Managed", 2)
    assert_equal "200", get("/rooms/closeds/#{room}/edit", as: @eve).code
    assert_equal "403", patch("/rooms/closeds/#{room}", fields("Mine"), as: @eve).code
    assert_equal "403", delete("/rooms/#{room}", as: @eve).code
    hidden = create("closeds", "Hidden")
    assert_equal "404", patch("/rooms/closeds/#{hidden}", fields("Mine"), as: @eve).code
    assert_equal "404", delete("/rooms/#{hidden}", as: @eve).code
    boss = person("chief", role: 1)
    Server.insert(:memberships, room_id: room, user_id: boss)
    assert_equal "303", delete("/rooms/#{room}", as: sign_in("chief")).code
    assert_equal "302", get("/rooms/#{room}", as: @ada).code
  end

  def test_the_same_people_share_one_direct_room
    third = person("third")
    rooms = Array.new(4) { |n| Thread.new { post("/rooms/directs", people(2), as: n.even? ? @ada : @ada)["location"] } }.map(&:value)
    assert_equal 1, rooms.uniq.length
    assert_equal rooms[0], post("/rooms/directs?user_ids[]=1", {}, as: @eve)["location"]
    group = post("/rooms/directs", people(2, third), as: @ada)["location"]
    refute_equal rooms[0], group
    assert_equal group, post("/rooms/directs", people(1, 2), as: sign_in("third"))["location"]
    assert_equal "200", get("/rooms/directs/new", as: @ada, turbo_frame: "direct_rooms_control").code
  end

  def test_anyone_in_a_direct_room_can_delete_it
    other = person("other")
    room = post("/rooms/directs", people(other), as: @ada)["location"][/\d+/].to_i
    say(room, "<p>hi</p>", as: @ada)
    assert_includes get("/rooms/directs/#{room}/edit", as: @ada).body, "Delete Ping"
    assert_equal "404", get("/rooms/closeds/#{room}/edit", as: @ada).code
    assert_equal "404", patch("/rooms/closeds/#{room}", fields("No"), as: @ada).code
    assert_equal "404", delete("/rooms/directs/#{room}", as: @eve).code
    assert_equal "303", delete("/rooms/directs/#{room}", as: sign_in("other")).code
    assert_equal "302", get("/rooms/#{room}", as: @ada).code
  end

  def test_deleting_a_long_room_leaves_nothing_behind
    room = create("closeds", "Long")
    Server.db.transaction do
      1200.times { |n| Server.insert(:messages, room_id: room, creator_id: 1, client_message_id: "gone-#{n}") }
    end
    say(room, "<p>last</p>", as: @ada)
    assert_equal "303", delete("/rooms/#{room}", as: @ada).code
    %w[messages memberships].each { |table| assert_equal [0], Server.db.execute("SELECT COUNT(*) FROM #{table} WHERE room_id = ?", [room]).flatten }
    assert_empty Server.db.execute("PRAGMA foreign_key_check")
  end

  def test_the_bell_steps_through_its_settings
    room = create("opens", "Quiet")
    assert_includes get("/rooms/#{room}/involvement", as: @eve, turbo_frame: "bell").body, "involvement=everything"
    assert_equal "/rooms/#{room}/involvement", put("/rooms/#{room}/involvement?involvement=invisible", {}, as: @eve)["location"]
    refute_includes get("/users/me/sidebar", as: @eve).body, "list_room_#{room}"
    assert_equal "422", put("/rooms/#{room}/involvement?involvement=loud", {}, as: @eve).code
    assert_equal "404", put("/rooms/1/involvement?involvement=nothing", {}, as: @eve).code
  end

  def test_home_opens_the_last_room_visited
    room = create("closeds", "Visited")
    visit = get("/rooms/#{room}", as: @ada)["set-cookie"][/last_room=\d+/]
    assert_equal "/rooms/#{room}", get("/", as: "#{@ada}; #{visit}")["location"]
    delete("/rooms/#{room}", as: @ada)
    assert_equal "/rooms/1", get("/", as: "#{@ada}; #{visit}")["location"]
    assert_equal "/rooms/opens/2/edit", get("/rooms/2/settings", as: @ada)["location"]
  end

  def test_only_administrators_create_rooms_when_the_account_says_so
    Server.db.execute("UPDATE accounts SET settings = ?", [%({"restrict_room_creation_to_administrators":true})])
    assert_equal "403", get("/rooms/opens/new", as: @ada).code
    assert_equal "403", post("/rooms/closeds", fields("No"), as: @ada).code
    assert_equal "303", post("/rooms/directs", people(2), as: @ada).code
  ensure
    Server.db.execute("UPDATE accounts SET settings = NULL")
  end

  def test_refuses_bad_names
    ["", "  ", "x" * 101, "\xFF"].each { |name| assert_equal "422", post("/rooms/opens", fields(name), as: @ada).code }
    assert_includes get("/rooms/opens/new", as: @ada).body, %(action="/rooms/opens")
    assert_includes get("/rooms/closeds/new", as: @ada).body, %(action="/rooms/closeds")
  end

  private

  def people(*ids) = ids.map { |id| ["user_ids[]", id] }
  def fields(name, *ids) = [["room[name]", name]] + people(*ids)

  def create(kind, name, *ids)
    res = post("/rooms/#{kind}", fields(name, *ids), as: @ada)
    assert_equal "303", res.code, res.body
    res["location"][/\d+/].to_i
  end
end
