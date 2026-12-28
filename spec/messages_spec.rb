require "json"
require "spec_helper"

module MessagesHelpers
  # Signed by Rails 8 for user 2 (Eve) with SECRET_KEY_BASE "s" * 64, as a Rails database keeps them.
  RAILS_MENTION = "eyJfcmFpbHMiOnsiZGF0YSI6ImdpZDovL2NhbXBmaXJlL1VzZXIvMj9leHBpcmVzX2luIiwicHVyIjoiYXR0YWNoYWJsZSJ9fQ==--0b11a326dc309fab019a19b8539c2ea35cc3a6b9"
  # The same key's sgid for a room, which names no one to mention.
  RAILS_ROOM = "eyJfcmFpbHMiOnsiZGF0YSI6ImdpZDovL2NhbXBmaXJlL1Jvb20vMj9leHBpcmVzX2luIiwicHVyIjoiYXR0YWNoYWJsZSJ9fQ==--2ec8bb93a39c875f832119d7f336bbf14634d00a"

  def listed(res) = res.body.scan(/<div id="message_(\d+)"/).flatten.map(&:to_i)

  def found(query) = listed(get("/searches?q=#{query}", as: ada))

  def stored(id) = Server.db[:action_text_rich_texts].where(record_type: "Message", record_id: id).get(:body)
end

include MessagesHelpers

describe "Messages" do
  let(:ada) { sign_in("ada") }
  let(:eve) { sign_in("eve") }

  context "posting" do
    it "returns a Turbo stream and shows the message in the room" do
      res = post("/rooms/1/messages", { "message[body]" => "<p>Hello 猫</p>" }, as: ada)
      expect(res["content-type"]).to match(%r{\Atext/vnd\.turbo-stream\.html})
      expect(res.body).to include(%(action="append" target="messages_room_1"))
      expect(get("/rooms/1", as: ada).body).to include("Hello 猫")
    end

    it "removes unsafe markup" do
      body = %(<p onclick="x()">ok <script>alert(1)</script><a href="javascript:x">link</a><strong>bold</strong></p>)
      id = say(1, body, as: ada)
      html = stored(id)
      expect(html).to include("<strong>bold</strong>")
      %w[script javascript onclick alert].each { |unsafe| expect(html).not_to include(unsafe) }
    end

    it "refuses empty, oversized and badly encoded messages" do
      expect(post("/rooms/1/messages", { "message[body]" => "<p> </p>" }, as: ada).code).to eq("422")
      expect(post("/rooms/1/messages", { "message[body]" => "a" * 100_001 }, as: ada).code).to eq("422")
      expect(post("/rooms/1/messages", { "message[body]" => "\xFF" }, as: ada).code).to eq("422")
    end

    it "refuses HTML nested too deeply to clean" do
      expect(post("/rooms/1/messages", { "message[body]" => "#{"<div>" * 500}deep" }, as: ada).code).to eq("422")
    end

    it "still shows a room whose link preview is nested too deeply to read" do
      preview = %(<action-text-attachment content-type="application/vnd.actiontext.opengraph-embed" content="#{"&lt;div&gt;" * 500}"></action-text-attachment>)
      say(1, "<p>before#{preview}after</p>", as: ada)
      res = get("/rooms/1", as: ada)
      expect(res.code).to eq("200")
      expect(res.body).to include("before")
    end

    it "takes messages from many people at once" do
      ids = Array.new(8) { |i| Thread.new { Array.new(10) { |j| say(2, "<p>#{i}.#{j}</p>", as: i.even? ? ada : eve) } } }.flat_map(&:value)
      expect(ids.uniq.length).to eq(80)
    end

    it "is only for members" do
      res = post("/rooms/1/messages", { "message[body]" => "hi" }, as: eve)
      expect([res.code, res["content-type"]]).to eq(["404", "text/html; charset=utf-8"])
    end

    it "marks disconnected members unread" do
      say(2, "<p>unread</p>", as: ada)
      unread = Server.db[:memberships].where(room_id: 2, user_id: 2).get(:unread_at)
      expect(unread).not_to be_nil
    end

    it "does not post a retry twice" do
      form = { "message[body]" => "<p>once</p>", "message[client_message_id]" => "retry-1" }
      bodies = Array.new(6) { Thread.new { post("/rooms/2/messages", form, as: ada).body } }.map(&:value)
      expect(bodies.map { |body| body[/id="message_(\d+)"/, 1] }.uniq.length).to eq(1)
      expect(post("/rooms/2/messages", form, as: eve).body[/id="message_(\d+)"/, 1]).not_to eq(bodies[0][/id="message_(\d+)"/, 1])
    end

    it "renders a new post and its retry the same" do
      ["  Hello, world!  ", "https://example.org", "A &amp; B", "<p>Hello 猫</p>"].each_with_index do |body, n|
        form = { "message[body]" => body, "message[client_message_id]" => "saved-#{n}" }
        first = post("/rooms/2/messages", form, as: ada)
        expect(first.code).to eq("200")
        retry_form = form.merge("message[body]" => "different")
        expect(post("/rooms/2/messages", retry_form, as: ada).body).to eq(first.body)
        expect(first.body).to include('href="https://example.org"') if n == 1
      end
    end

    it "keeps to HTML's rules for plain text" do
      expect(post("/rooms/2/messages", { "message[body]" => "   " }, as: ada).code).to eq("422")
      expect(stored(say(2, "  hi  ", as: ada))).to eq("  hi  ")
      expect(stored(say(2, "a & b < c > d", as: ada))).to eq("a &amp; b &lt; c &gt; d")
    end

    it "removes more unsafe markup" do
      {
        %(<svg><a xlink:href="javascript:alert(1)"><text>x</text></a></svg><p>ok</p>) => "<p>ok</p>",
        %(<custom><custom><p>ok</p></custom></custom>) => "<p>ok</p>",
        %(<p style="color:red" data-controller="x">ok</p>) => "<p>ok</p>",
        %(<a href=" JaVaScRiPt:alert(1)">ok</a>) => %(<a rel="nofollow noopener noreferrer">ok</a>),
        %(<a href="data:text/html,x">ok</a>) => %(<a rel="nofollow noopener noreferrer">ok</a>),
        %(<a href="//evil.test">ok</a>) => %(<a rel="nofollow noopener noreferrer">ok</a>),
        %(<math><mi>x</mi></math><img src=x onerror=alert(1)><p>ok</p>) => "<p>ok</p>"
      }.each { |body, clean| expect(stored(say(2, body, as: ada))).to eq(clean) }
    end
  end

  context "reading" do
    it "returns what a page missed on refresh" do
      old = say(1, "<p>before</p>", as: ada)
      sleep 0.01
      since = (Time.now.to_f * 1000).to_i
      sleep 0.01
      fresh = say(1, "<p>missed</p>", as: ada)
      messages = Server.db[:messages]
      messages.where(id: old).update(updated_at: messages.where(id: fresh).get(:updated_at))
      body = get("/rooms/1/refresh?since=#{since}", as: ada).body
      expect(body).to match(/action="append" target="messages_room_1".*id="message_#{fresh}"/m)
      expect(body).to include(%(action="replace" target="message_#{old}"))
      expect(get("/rooms/1/refresh?since=#{since + 60_000}", as: ada).body).to be_empty
      expect(get("/rooms/1/refresh?since=0", as: eve).code).to eq("404")
    end

    it "pages through messages with equal times" do
      room = Server.insert(:rooms, name: "Long", type: "Rooms::Closed", creator_id: 1)
      Server.insert(:memberships, room_id: room, user_id: 1)
      ids = Array.new(95) { |n| Server.insert(:messages, room_id: room, creator_id: 1, client_message_id: "long-#{n}") }
      url = "/rooms/#{room}/messages"
      expect(listed(get(url, as: ada))).to eq(ids.last(40))
      expect(listed(get("#{url}?before=#{ids[55]}", as: ada))).to eq(ids[15, 40])
      expect(listed(get("#{url}?before=#{ids[15]}", as: ada))).to eq(ids.first(15))
      expect(listed(get("#{url}?after=#{ids[55]}", as: ada))).to eq(ids[56, 39])
      expect(get("#{url}?before=#{ids.first}", as: ada).code).to eq("204")
      expect(get("#{url}?after=#{ids.last}", as: ada).code).to eq("204")
      expect(get("#{url}?before=999999", as: ada).code).to eq("404")
      expect(get(url, as: eve).code).to eq("404")
      expect(listed(get("/rooms/#{room}/@#{ids[50]}", as: ada))).to eq(ids[10, 81])
      expect(listed(get("/rooms/#{room}/@999999", as: ada))).to eq(ids.last(40))
      expect(get("/rooms/#{room}/x#{ids[50]}", as: ada).code).to eq("404")
    end

    it "does not send an unchanged page again" do
      id = say(2, "<p>etag</p>", as: ada)
      ["/rooms/2", "/rooms/2/messages"].each do |path|
        tag = get(path, as: ada)["etag"]
        again = get(path, as: ada, if_none_match: tag)
        expect([again.code, again.body]).to eq(["304", nil])
        patch("/messages/#{id}", { "message[body]" => "<p>etag #{path}</p>" }, as: ada)
        expect(get(path, as: ada, if_none_match: tag).code).to eq("200")
      end
    end
  end

  context "searching" do
    it "stems words and takes operators literally" do
      id = say(1, "<p>salt AND pepper</p>", as: ada)
      expect(get("/searches?q=peppers+AND", as: ada).body).to include(%(id="message_#{id}"))
      expect(get("/searches?q=%22+OR+%28", as: ada).code).to eq("200")
    end

    it "keeps recent searches" do
      id = person("finder")
      finder = sign_in("finder")
      res = post("/searches", { "q" => %(salt, "pepper" & more) }, as: finder)
      expect([res.code, res["location"]]).to eq(["303", "/searches?q=salt%20pepper%20more"])
      12.times { |n| post("/searches", { "q" => "query #{n}" }, as: finder) }
      post("/searches", { "q" => "query 5" }, as: finder)
      recent = Server.db[:searches].where(user_id: id).reverse_order(:updated_at).select_map(:query)
      expect(recent.length).to eq(10)
      expect(recent.first).to eq("query 5")
      expect(get("/searches", as: finder).body).to include("“query 11”")
      expect(delete("/searches/clear", as: finder).code).to eq("303")
      expect(get("/searches", as: finder).body).not_to include("“query 11”")
    end

    it "hides rooms the user is not in" do
      id = say(1, "<p>confidential</p>", as: ada)
      expect(get("/searches?q=confidential", as: eve).body).not_to include(%(id="message_#{id}"))
    end

    # Rails Campfire lists the newest 100 matches by id since edaab3e, not by time (an imported
    # message can be older than its id).
    it "lists the newest matches by id" do
      first = say(2, "<p>chronology</p>", as: ada)
      second = say(2, "<p>chronology</p>", as: ada)
      Server.db[:messages].where(id: second).update(created_at: "2020-01-01 00:00:00")
      expect(found("chronology")).to eq([first, second])
    end
  end

  context "changing" do
    it "updates the page and the search" do
      id = say(2, "<p>aardvark</p>", as: ada)
      expect(get("/rooms/2/messages/#{id}/edit", as: ada).body).to include("lexxy-editor")
      res = patch("/rooms/2/messages/#{id}", { "message[body]" => "<p>buffalo<script>x</script></p>" }, as: ada)
      expect([res.code, res["location"]]).to eq(["303", "/rooms/2/messages/#{id}"])
      expect(stored(id)).to eq("<p>buffalo</p>")
      expect(found("aardvark")).not_to include(id)
      expect(found("buffalo")).to include(id)
      frame = get("/messages/#{id}", as: eve, turbo_frame: "edit_message_#{id}").body
      expect(frame).to include("buffalo")
      expect(frame).not_to include("<html>")
      expect(patch("/messages/#{id}", { "message[body]" => " " }, as: ada).code).to eq("422")
    end

    it "removes a deleted message everywhere" do
      id = say(2, "<p>wombat</p>", as: ada)
      post("/messages/#{id}/boosts", { "boost[content]" => "ok" }, as: eve)
      expect(delete("/messages/#{id}", as: ada).body).to include(%(action="remove" target="message_#{id}"))
      expect(get("/messages/#{id}", as: ada).code).to eq("404")
      expect(found("wombat")).not_to include(id)
      expect(stored(id)).to be_nil
      expect(Server.db[:boosts].where(message_id: id).count).to eq(0)
    end

    it "works with plain forms" do
      id = say(2, "<p>walrus</p>", as: ada)
      expect(post("/messages/#{id}", { "_method" => "patch", "message[body]" => "<p>narwhal</p>" }, as: ada).code).to eq("303")
      expect(get("/rooms/2", as: ada).body).to include("narwhal")
      expect(post("/messages/#{id}", { "_method" => "delete" }, as: eve).code).to eq("403")
      post("/messages/#{id}", { "_method" => "delete" }, as: ada)
      expect(get("/rooms/2", as: ada).body).not_to include("narwhal")
      expect(post("/messages/#{id}", { "_method" => "\xFF" }, as: ada).code).to eq("405")
      expect(get("/up").code).to eq("200")
    end

    it "is for the author and administrators" do
      id = say(2, "<p>mine</p>", as: ada)
      expect(get("/messages/#{id}/edit", as: eve).code).to eq("403")
      expect(patch("/messages/#{id}", { "message[body]" => "theirs" }, as: eve).code).to eq("403")
      expect(delete("/messages/#{id}", as: eve).code).to eq("403")
      boss = person("boss", role: 1)
      Server.insert(:memberships, room_id: 2, user_id: boss)
      expect(patch("/messages/#{id}", { "message[body]" => "<p>moderated</p>" }, as: sign_in("boss")).code).to eq("303")
      hidden = say(1, "<p>hidden</p>", as: ada)
      ["/messages/#{hidden}", "/rooms/2/messages/#{hidden}", "/messages/#{hidden}/boosts", "/messages/#{hidden}/edit"].each do |path|
        expect(get(path, as: eve).code).to eq("404")
      end
      expect(get("/rooms/2/messages/#{hidden}", as: ada).code).to eq("404")
      expect(delete("/messages/#{hidden}", as: eve).code).to eq("404")
    end
  end

  it "boosts a message" do
    id = say(2, "<p>boost me</p>", as: ada)
    expect(get("/messages/#{id}/boosts/new", as: eve).body).to include("boost[content]")
    res = post("/messages/#{id}/boosts", { "boost[content]" => "猫" * 16 }, as: eve)
    expect([res.code, res["location"]]).to eq(["303", "/messages/#{id}/boosts"])
    expect(post("/messages/#{id}/boosts", { "boost[content]" => "猫" * 17 }, as: eve).code).to eq("422")
    expect(post("/messages/#{id}/boosts", { "boost[content]" => "  " }, as: eve).code).to eq("422")
    body = get("/messages/#{id}/boosts", as: ada, turbo_frame: "boosts").body
    expect(body).to include("猫" * 16)
    boost = body[/id="boost_(\d+)"/, 1]
    expect(delete("/messages/#{id}/boosts/#{boost}", as: ada).code).to eq("403")
    other = say(2, "<p>other</p>", as: ada)
    expect(delete("/messages/#{other}/boosts/#{boost}", as: eve).code).to eq("404")
    expect(delete("/messages/#{id}/boosts/#{boost}", as: eve).body).to include(%(target="boost_#{boost}"))
    expect(get("/messages/#{id}/boosts", as: ada).body).not_to include("boost_#{boost}")
  end

  context "mentions" do
    it "are searchable and shown" do
      prompt = get("/autocompletable/users?room_id=2&filter=ev", as: ada).body
      expect(prompt).not_to include("Ada")
      sgid = prompt[/search="Eve" sgid="([^"]+)"/, 1]
      id = say(2, %(<p>ask <action-text-attachment sgid="#{sgid}" content-type="application/vnd.campfire.mention" content="<script>x</script>"></action-text-attachment></p>), as: ada)
      expect(Server.db[:message_search_index].where(rowid: id).select_map(:body)).to eq(["ask @Eve"])
      page = get("/messages/#{id}", as: ada).body
      expect(page).to match(/class="mention".*Eve/m)
      expect(page).not_to include("<script>x")
      forged = say(2, %(<p>ask <action-text-attachment sgid="forged"></action-text-attachment></p>), as: ada)
      expect(get("/messages/#{forged}", as: ada).body).to include("Missing attachment")
    end

    it "read and write Rails' form" do
      prompt = get("/autocompletable/users?room_id=2&filter=ev", as: ada).body
      expect(prompt[/search="Eve" sgid="([^"]+)"/, 1]).to eq(RAILS_MENTION)
      # Rails shows a person's mention whatever its signature, and reads the Marshal form Rails 7 wrote.
      marshaled = [{ "_rails" => { "message" => [Marshal.dump("gid://campfire/User/2")].pack("m0"), "exp" => nil, "pur" => "attachable" } }.to_json].pack("m0")
      [RAILS_MENTION, RAILS_MENTION.sub("--0", "--1"), "#{marshaled}--#{"0" * 40}"].each do |sgid|
        id = say(2, %(<p>ask <action-text-attachment sgid="#{sgid}" content-type="application/vnd.campfire.mention"></action-text-attachment></p>), as: ada)
        expect(get("/messages/#{id}", as: ada).body).to(match(/class="mention".*Eve/m), sgid)
      end
      room = say(2, %(<p>ask <action-text-attachment sgid="#{RAILS_ROOM}"></action-text-attachment></p>), as: ada)
      expect(get("/messages/#{room}", as: ada).body).to include("Missing attachment")
      huge = [%({"_rails":{"data":"gid://campfire/User/#{2**63}","pur":"attachable"}})].pack("m0")
      huge_id = say(2, %(<p>ask <action-text-attachment sgid="#{huge}--0"></action-text-attachment></p>), as: ada)
      expect(get("/messages/#{huge_id}", as: ada).body).to include("Missing attachment")
    end

    it "suggest people" do
      people = JSON.parse(get("/autocompletable/users?query=AD&room_id=1", as: ada, accept: "application/json").body)
      expect(people.map { |found| found.values_at("name", "value") }).to eq([["Ada", 1]])
      expect(JSON.parse(get("/autocompletable/users?query=eve&room_id=1", as: ada, accept: "application/json").body)).to be_empty
      expect(JSON.parse(get("/autocompletable/users?query=%25", as: ada, accept: "application/json").body)).to be_empty
      expect(get("/autocompletable/users?room_id=1", as: eve).code).to eq("404")
    end
  end
end
