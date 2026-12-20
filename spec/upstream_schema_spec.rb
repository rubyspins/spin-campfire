require "spec_helper"

# Upstream Campfire's database at b48ff19: what this app makes, how it brings a 90b3300 one up to
# it, and rooms.messages_count staying right through this app's writes.
module UpstreamSchemaHelpers
  NEW_VERSIONS = %w[20261004225000 20261005022000 20261007190000 20261201150000 20261203200000 20261204130000
                    20261205120000].freeze
  COUNT_TRIGGERS = %w[messages_ad_rooms_messages_count messages_ai_rooms_messages_count
                      messages_au_rooms_messages_count].freeze
  NEW_TABLES = %w[custom_emojis import_origins imports].freeze

  def migrate(app)
    env = {"DATABASE_PATH" => app.db.filename, "STORAGE_PATH" => app.storage_dir, "SECRET_KEY_BASE" => "s" * 64}
    expect(system(env, "#{Server::ROOT}/#{Server::COMMAND}", "migrate", out: File::NULL, err: File::NULL)).to be_truthy
  end

  def count(room) = Server.db.execute("SELECT messages_count FROM rooms WHERE id = ?", [room]).flatten.first

  def actual(room) = Server.db.execute("SELECT COUNT(*) FROM messages WHERE room_id = ?", [room]).flatten.first

  def tables(db) = db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").flatten

  def triggers(db) = db.execute("SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'messages_%' ORDER BY name").flatten

  def columns(db, table) = db.execute("SELECT name FROM pragma_table_info(?)", [table]).flatten
end

include UpstreamSchemaHelpers

describe "Upstream's schema" do
  it "is at b48ff19 in a new database" do
    db = Server.db
    expect(tables(db) & NEW_TABLES).to eq(NEW_TABLES)
    expect(triggers(db)).to eq(COUNT_TRIGGERS)
    expect(columns(db, "rooms")).to include("messages_count")
    indexes = db.execute("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'messages'").flatten
    expect(indexes).to include("index_messages_on_room_id_and_created_at")
    expect(indexes).to include("index_messages_on_room_id_and_updated_at")
    expect(NEW_VERSIONS - db.execute("SELECT version FROM schema_migrations").flatten).to be_empty
  end

  it "counts messages through posts, deletes and deleted rooms" do
    ada = sign_in("ada")
    id = post("/rooms/closeds", {"room[name]" => "Counted", "user_ids[]" => "1"}, as: ada)["location"][/\d+/].to_i
    first = say(id, "<p>one</p>", as: ada)
    say(id, "<p>two</p>", as: ada)
    expect(count(id)).to eq(2)
    delete("/messages/#{first}", as: ada)
    expect(count(id)).to eq(1)
    say(LOBBY, "<p>elsewhere</p>", as: ada)
    expect(count(LOBBY)).to eq(actual(LOBBY))
    delete("/rooms/#{id}", as: ada)
    expect(Server.db.execute("SELECT 1 FROM rooms WHERE id = ?", [id])).to be_empty
  end

  it "brings a 90b3300 database up to b48ff19" do
    app = Server::Fresh.new
    db = app.db
    db.execute("INSERT INTO users (id, name, email_address, created_at, updated_at) VALUES (1, 'Ada', '', ?, ?)", [Server::NOW, Server::NOW])
    db.execute("INSERT INTO users (id, name, role, created_at, updated_at) VALUES (2, 'Bot', 2, ?, ?)", [Server::NOW, Server::NOW])
    db.execute("INSERT INTO webhooks (user_id, url, created_at, updated_at) VALUES (2, ' ', ?, ?)", [Server::NOW, Server::NOW])
    db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (1, 'Lobby', 'Rooms::Open', 1, ?, ?)", [Server::NOW, Server::NOW])
    # Back to 90b3300, as Rails left it: no triggers, column, tables or versions from after it.
    COUNT_TRIGGERS.each { |name| db.execute("DROP TRIGGER #{name}") }
    NEW_TABLES.each { |name| db.execute("DROP TABLE #{name}") }
    db.execute("DROP INDEX index_messages_on_room_id_and_created_at")
    db.execute("DROP INDEX index_messages_on_room_id_and_updated_at")
    db.execute("ALTER TABLE rooms DROP COLUMN messages_count")
    db.execute("DELETE FROM schema_migrations WHERE version IN (#{NEW_VERSIONS.map { |v| "'#{v}'" }.join(", ")})")
    3.times { |i| db.execute("INSERT INTO messages (client_message_id, creator_id, room_id, created_at, updated_at) VALUES (?, 1, 1, ?, ?)", ["m#{i}", Server::NOW, Server::NOW]) }

    migrate(app)
    expect(db.execute("SELECT messages_count FROM rooms WHERE id = 1").flatten.first).to eq(3)
    expect(triggers(db)).to eq(COUNT_TRIGGERS)
    expect(tables(db) & NEW_TABLES).to eq(NEW_TABLES)
    expect(db.execute("SELECT email_address FROM users WHERE id = 1").flatten.first).to be_nil
    expect(db.execute("SELECT * FROM webhooks")).to be_empty
    expect(NEW_VERSIONS - db.execute("SELECT version FROM schema_migrations").flatten).to be_empty

    # Again, as at every start: nothing counted twice.
    migrate(app)
    expect(db.execute("SELECT messages_count FROM rooms WHERE id = 1").flatten.first).to eq(3)
  ensure
    db&.close
  end

  # A database Rails made at b48ff19 already has the triggers: this app leaves them as they are.
  it "keeps the Rails triggers of an upstream database" do
    app = Server::Fresh.new
    db = app.db
    before = db.execute("SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'messages_%'")
    db.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES (1, 'Ada', ?, ?)", [Server::NOW, Server::NOW])
    db.execute("INSERT INTO rooms (id, name, type, creator_id, messages_count, created_at, updated_at) VALUES (1, 'Lobby', 'Rooms::Open', 1, 7, ?, ?)", [Server::NOW, Server::NOW])
    migrate(app)
    expect(db.execute("SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'messages_%'")).to eq(before)
    expect(db.execute("SELECT messages_count FROM rooms WHERE id = 1").flatten.first).to eq(7)
  ensure
    db&.close
  end
end
