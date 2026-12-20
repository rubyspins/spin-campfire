require "spec_helper"
require "zlib"

module RoomsHelpers
  def people(*ids) = ids.map { |id| ["user_ids[]", id] }

  def fields(name, *ids) = [["room[name]", name]] + people(*ids)

  def create(kind, name, *ids)
    res = post("/rooms/#{kind}", fields(name, *ids), as: @ada)
    expect(res.code).to(eq("303"), res.body)
    res["location"][/\d+/].to_i
  end
end

include RoomsHelpers

describe "Rooms" do
  before do
    @ada = sign_in("ada")
    @eve = sign_in("eve")
  end

  it "shows a room to its members" do
    res = get("/rooms/#{PRIVATE}", as: sign_in("ada"))
    expect(res.code).to eq("200")
    expect(res.body).to include(%(id="messages_room_1"))
    # The frontend parses this one with new URL, which needs a full address.
    expect(res.body).to include(%(data-messages-page-url-value="http://127.0.0.1:#{Server.port}/rooms/1/messages"))
  end

  # Pages are kept by road/page_cache: gzipped for clients that take it, and dropped when
  # anything is saved, by this worker or another process.
  it "kept pages are gzipped and follow new messages" do
    ada = sign_in("ada")
    first = get("/rooms/2", as: ada, accept_encoding: "gzip")
    expect([first["content-encoding"], first["vary"].include?("accept-encoding")]).to eq(["gzip", true])
    expect(Zlib.gunzip(first.body)).to include(%(id="messages_room_2"))
    expect(get("/rooms/2", as: ada, accept_encoding: "gzip").body.b).to eq(first.body.b)

    id = say(2, "<p>kept page</p>", as: ada)
    expect(Zlib.gunzip(get("/rooms/2", as: ada, accept_encoding: "gzip").body)).to include(%(id="message_#{id}"))
    Server.db.execute("UPDATE action_text_rich_texts SET body = '<p>changed elsewhere</p>' WHERE record_type = 'Message' AND record_id = ?", [id])
    expect(get("/rooms/2", as: ada).body).to include("changed elsewhere")
  end

  it "kept pages are never shared between people" do
    ada = sign_in("ada")
    eve = sign_in("eve")
    say(1, "<p>only for members</p>", as: ada)
    expect(get("/rooms/1", as: ada).body).to include("only for members")
    expect(get("/searches?q=members", as: eve).body).not_to include("only for members")
    expect(get("/searches?q=members", as: ada).body).to include("only for members")
  end

  it "hides a room from everyone else" do
    eve = sign_in("eve")
    [PRIVATE, 999].each do |id|
      res = get("/rooms/#{id}", as: eve)
      expect([res.code, URI(res["location"]).path]).to eq(["302", "/"])
      flashed = res["set-cookie"].split(";").first
      expect(get("/rooms/#{LOBBY}", as: flashed).body).to include("Room not found or inaccessible")
    end
    expect(get("/rooms/#{LOBBY}", as: eve).body).not_to include("Room not found or inaccessible")
    expect(get("/rooms/#{PRIVATE}/settings", as: eve).code).to eq("404")
  end

  it "opens the oldest room first" do
    room = Server.insert(:rooms, name: "Older", type: "Rooms::Open", creator_id: 1, created_at: "2020-01-01 00:00:00")
    Server.insert(:memberships, room_id: room, user_id: 2)
    expect(URI(get("/", as: sign_in("eve"))["location"]).path).to eq("/rooms/#{room}")
  ensure
    Server.db.execute("DELETE FROM memberships WHERE room_id = ?", [room])
    Server.db.execute("DELETE FROM rooms WHERE id = ?", [room])
  end

  it "shows a message whose author is gone" do
    room = create("opens", "Orphans")
    Server.insert(:messages, room_id: room, creator_id: 999_999, client_message_id: "orphan")
    res = get("/rooms/#{room}", as: @eve)
    expect(res.code).to eq("200")
    expect(res.body).to include("Failed to load message content")
  ensure
    delete("/rooms/#{room}", as: @ada) if room # the orphan would fail the foreign key check
  end

  it "missing pages show rails error page to people only" do
    eve = sign_in("eve")
    res = get("/no-such-page", as: eve, accept: "text/html")
    expect(res.code).to eq("404")
    expect(res.body).to include("We can’t find that (404)")
    expect(get("/no-such-page", as: eve).body.to_s).not_to include("<html")
    expect(get("/no-such-page", accept: "text/html").body).to include("We can’t find that (404)")
    expect(get("/rooms/#{LOBBY}", accept: "text/html")["location"]).to eq("/session/new")
    ["/rooms/#{LOBBY}/refresh", "/account/users", "/webmanifest"].each do |path|
      expect(get(path, as: eve, accept: "text/html,application/xhtml+xml,*/*;q=0.8").code).to eq("406")
    end
    expect(get("/rooms/#{LOBBY}/refresh", as: eve, accept: "text/vnd.turbo-stream.html, text/html").code).to eq("200")
    expect(get("/rooms/#{PRIVATE}/settings", as: eve, accept: "text/html", turbo_frame: "x").body.to_s).not_to include("<html")
  end

  it "everyone joins an open room" do
    room = create("opens", "All hands")
    expect(members(room)).to eq(Server.db.execute("SELECT id FROM users WHERE status = 0 ORDER BY id").flatten)
    expect(get("/rooms/#{room}", as: @eve).body).to include("All hands")
    expect(get("/users/me/sidebar", as: @eve).body).to include("list_room_#{room}")
  end

  it "the sidebar is a page unless a frame asks" do
    page = get("/users/me/sidebar", as: @eve).body
    expect(page).to match(%r{\A<!DOCTYPE html>.*<turbo-frame id="user_sidebar".*</html>\s*\z}m)
    frame = get("/users/me/sidebar", as: @eve, turbo_frame: "user_sidebar").body
    expect(frame).to match(/\A<turbo-frame id="user_sidebar"/)
    expect(frame).not_to include("</html>")
  end

  it "a closed room has its creator and the chosen people" do
    gone = person("gone#{rand(10**9)}", status: 1)
    expect(members(create("closeds", "Chosen", 2, gone, 999))).to eq([1, 2])
    alone = create("closeds", "Alone")
    expect(members(alone)).to eq([1])
    expect(get("/rooms/#{alone}", as: @eve).code).to eq("302")
  end

  it "a removed member loses the room at once" do
    room = create("closeds", "Shrinking", 2)
    expect(get("/rooms/#{room}", as: @eve).code).to eq("200")
    expect(patch("/rooms/closeds/#{room}", fields("Smaller", 1), as: @ada)["location"]).to eq("/rooms/#{room}")
    expect(get("/rooms/#{room}", as: @eve).code).to eq("302")
    ["/rooms/#{room}/messages", "/rooms/#{room}/refresh"].each { |path| expect(get(path, as: @eve).code).to eq("404") }
    res = post("/rooms/#{room}/messages", {"message[body]" => "hi"}, as: @eve)
    expect(res.code).to eq("404")
    expect(res.body).to include("This room was deleted.")
  end

  it "a shared room changes type and keeps settings" do
    room = create("closeds", "Growing")
    put("/rooms/#{room}/involvement", {"involvement" => "everything"}, as: @ada)
    expect(get("/rooms/opens/#{room}/edit", as: @ada).body).to match(%r{action="/rooms/opens/#{room}"})
    patch("/rooms/opens/#{room}", fields("Grown"), as: @ada)
    expect(members(room)).to include(2)
    expect(Server.db.execute("SELECT name, type FROM rooms WHERE id = ?", [room]).first).to eq(["Grown", "Rooms::Open"])
    expect(Server.db.execute("SELECT involvement FROM memberships WHERE room_id = ? AND user_id = 1", [room]).flatten).to eq(["everything"])
    page = get("/rooms/closeds/#{room}/edit", as: @ada).body
    expect(page).to match(/value="1" checked/)
    expect(patch("/rooms/closeds/#{room}", fields("Left", 2), as: @ada)["location"]).to eq("/")
    expect(members(room)).to eq([2])
  end

  it "a room always keeps someone" do
    room = create("closeds", "Kept")
    patch("/rooms/closeds/#{room}", fields("Kept"), as: @ada)
    expect(members(room)).to eq([1])
  end

  it "only the creator or an administrator manages a room" do
    room = create("closeds", "Managed", 2)
    expect(get("/rooms/closeds/#{room}/edit", as: @eve).code).to eq("200")
    expect(patch("/rooms/closeds/#{room}", fields("Mine"), as: @eve).code).to eq("403")
    expect(delete("/rooms/#{room}", as: @eve).code).to eq("403")
    hidden = create("closeds", "Hidden")
    expect(patch("/rooms/closeds/#{hidden}", fields("Mine"), as: @eve).code).to eq("404")
    expect(delete("/rooms/#{hidden}", as: @eve).code).to eq("404")
    boss = person("chief", role: 1)
    Server.insert(:memberships, room_id: room, user_id: boss)
    expect(delete("/rooms/#{room}", as: sign_in("chief")).code).to eq("303")
    expect(get("/rooms/#{room}", as: @ada).code).to eq("302")
  end

  it "the same people share one direct room" do
    third = person("third")
    rooms = Array.new(4) { |n| Thread.new { post("/rooms/directs", people(2), as: n.even? ? @ada : @ada)["location"] } }.map(&:value)
    expect(rooms.uniq.length).to eq(1)
    expect(post("/rooms/directs?user_ids[]=1", {}, as: @eve)["location"]).to eq(rooms[0])
    group = post("/rooms/directs", people(2, third), as: @ada)["location"]
    expect(group).not_to eq(rooms[0])
    expect(post("/rooms/directs", people(1, 2), as: sign_in("third"))["location"]).to eq(group)
    expect(get("/rooms/directs/new", as: @ada, turbo_frame: "direct_rooms_control").code).to eq("200")
  end

  it "anyone in a direct room can delete it" do
    other = person("other")
    room = post("/rooms/directs", people(other), as: @ada)["location"][/\d+/].to_i
    say(room, "<p>hi</p>", as: @ada)
    expect(get("/rooms/directs/#{room}/edit", as: @ada).body).to include("Delete Ping")
    expect(get("/rooms/closeds/#{room}/edit", as: @ada).code).to eq("404")
    expect(patch("/rooms/closeds/#{room}", fields("No"), as: @ada).code).to eq("404")
    expect(delete("/rooms/directs/#{room}", as: @eve).code).to eq("404")
    expect(delete("/rooms/directs/#{room}", as: sign_in("other")).code).to eq("303")
    expect(get("/rooms/#{room}", as: @ada).code).to eq("302")
  end

  it "deleting a long room leaves nothing behind" do
    room = create("closeds", "Long")
    Server.db.transaction do
      1200.times { |n| Server.insert(:messages, room_id: room, creator_id: 1, client_message_id: "gone-#{n}") }
    end
    say(room, "<p>last</p>", as: @ada)
    expect(delete("/rooms/#{room}", as: @ada).code).to eq("303")
    %w[messages memberships].each { |table| expect(Server.db.execute("SELECT COUNT(*) FROM #{table} WHERE room_id = ?", [room]).flatten).to eq([0]) }
    expect(Server.db.execute("PRAGMA foreign_key_check")).to be_empty
  end

  it "the bell steps through its settings" do
    room = create("opens", "Quiet")
    expect(get("/rooms/#{room}/involvement", as: @eve, turbo_frame: "bell").body).to include("involvement=everything")
    expect(put("/rooms/#{room}/involvement?involvement=invisible", {}, as: @eve)["location"]).to eq("/rooms/#{room}/involvement")
    expect(get("/users/me/sidebar", as: @eve).body).not_to include("list_room_#{room}")
    expect(put("/rooms/#{room}/involvement?involvement=loud", {}, as: @eve).code).to eq("422")
    expect(put("/rooms/1/involvement?involvement=nothing", {}, as: @eve).code).to eq("404")
  end

  it "home opens the last room visited" do
    room = create("closeds", "Visited")
    visit = get("/rooms/#{room}", as: @ada)["set-cookie"][/last_room=\d+/]
    expect(get("/", as: "#{@ada}; #{visit}")["location"]).to eq("/rooms/#{room}")
    delete("/rooms/#{room}", as: @ada)
    expect(get("/", as: "#{@ada}; #{visit}")["location"]).to eq("/rooms/1")
    expect(get("/rooms/2/settings", as: @ada)["location"]).to eq("/rooms/opens/2/edit")
  end

  it "only administrators create rooms when the account says so" do
    Server.db.execute("UPDATE accounts SET settings = ?", [%({"restrict_room_creation_to_administrators":true})])
    expect(get("/rooms/opens/new", as: @ada).code).to eq("403")
    expect(post("/rooms/closeds", fields("No"), as: @ada).code).to eq("403")
    expect(post("/rooms/directs", people(2), as: @ada).code).to eq("303")
  ensure
    Server.db.execute("UPDATE accounts SET settings = NULL")
  end

  it "refuses bad names" do
    ["", "  ", "x" * 101, "\xFF"].each { |name| expect(post("/rooms/opens", fields(name), as: @ada).code).to eq("422") }
    expect(get("/rooms/opens/new", as: @ada).body).to include(%(action="/rooms/opens"))
    expect(get("/rooms/closeds/new", as: @ada).body).to include(%(action="/rooms/closeds"))
  end
end
