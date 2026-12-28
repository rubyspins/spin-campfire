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
    env = { "DATABASE_PATH" => app.db_path, "STORAGE_PATH" => app.storage_dir, "SECRET_KEY_BASE" => "s" * 64 }
    expect(system(env, "#{Server::ROOT}/#{Server::COMMAND}", "migrate", out: File::NULL, err: File::NULL)).to be_truthy
  end

  def count(room) = Server.db[:rooms].where(id: room).get(:messages_count)

  def actual(room) = Server.db[:messages].where(room_id: room).count

  def tables(db) = db[:sqlite_master].where(type: "table").order(:name).select_map(:name)

  def triggers(db) = db[:sqlite_master].where(type: "trigger").where("name LIKE ?", "messages_%").order(:name).select_map(:name)

  def columns(db, table) = db.fetch_values("SELECT name FROM pragma_table_info(?)", [table]).flatten
end

include UpstreamSchemaHelpers

# A Rails Campfire is a SQLite file.
unless Server.postgres?
  describe "Upstream's schema" do
    it "is at b48ff19 in a new database" do
      db = Server.db
      expect(tables(db) & NEW_TABLES).to eq(NEW_TABLES)
      expect(triggers(db)).to eq(COUNT_TRIGGERS)
      expect(columns(db, "rooms")).to include("messages_count")
      indexes = db[:sqlite_master].where(type: "index", tbl_name: "messages").select_map(:name)
      expect(indexes).to include("index_messages_on_room_id_and_created_at")
      expect(indexes).to include("index_messages_on_room_id_and_updated_at")
      expect(NEW_VERSIONS - db[:schema_migrations].select_map(:version)).to be_empty
    end

    it "counts messages through posts, deletes and deleted rooms" do
      ada = sign_in("ada")
      id = post("/rooms/closeds", { "room[name]" => "Counted", "user_ids[]" => "1" }, as: ada)["location"][/\d+/].to_i
      first = say(id, "<p>one</p>", as: ada)
      say(id, "<p>two</p>", as: ada)
      expect(count(id)).to eq(2)
      delete("/messages/#{first}", as: ada)
      expect(count(id)).to eq(1)
      say(LOBBY, "<p>elsewhere</p>", as: ada)
      expect(count(LOBBY)).to eq(actual(LOBBY))
      delete("/rooms/#{id}", as: ada)
      expect(Server.db[:rooms].where(id:)).to be_empty
    end

    it "brings a 90b3300 database up to b48ff19" do
      app = Server::Fresh.new
      db = app.db
      db[:users].insert(id: 1, name: "Ada", email_address: "", created_at: Server::NOW, updated_at: Server::NOW)
      db[:users].insert(id: 2, name: "Bot", role: 2, created_at: Server::NOW, updated_at: Server::NOW)
      db[:webhooks].insert(user_id: 2, url: " ", created_at: Server::NOW, updated_at: Server::NOW)
      db[:rooms].insert(id: 1, name: "Lobby", type: "Rooms::Open", creator_id: 1, created_at: Server::NOW, updated_at: Server::NOW)
      # Back to 90b3300, as Rails left it: no triggers, column, tables or versions from after it.
      COUNT_TRIGGERS.each { |name| db.run("DROP TRIGGER #{name}") }
      NEW_TABLES.each { |name| db.drop_table(name) }
      db.run("DROP INDEX index_messages_on_room_id_and_created_at")
      db.run("DROP INDEX index_messages_on_room_id_and_updated_at")
      db.run("ALTER TABLE rooms DROP COLUMN messages_count")
      db[:schema_migrations].where(version: NEW_VERSIONS).delete
      3.times { |i| db[:messages].insert(client_message_id: "m#{i}", creator_id: 1, room_id: 1, created_at: Server::NOW, updated_at: Server::NOW) }

      migrate(app)
      expect(db[:rooms].where(id: 1).get(:messages_count)).to eq(3)
      expect(triggers(db)).to eq(COUNT_TRIGGERS)
      expect(tables(db) & NEW_TABLES).to eq(NEW_TABLES)
      expect(db[:users].where(id: 1).get(:email_address)).to be_nil
      expect(db[:webhooks].all).to be_empty
      expect(NEW_VERSIONS - db[:schema_migrations].select_map(:version)).to be_empty

      # Again, as at every start: nothing counted twice.
      migrate(app)
      expect(db[:rooms].where(id: 1).get(:messages_count)).to eq(3)
    ensure
      db&.close
    end

    # A database Rails made at b48ff19 already has the triggers: this app leaves them as they are.
    it "keeps the Rails triggers of an upstream database" do
      app = Server::Fresh.new
      db = app.db
      before = db[:sqlite_master].where(type: "trigger").where("name LIKE ?", "messages_%").select_rows(:name, :sql)
      db[:users].insert(id: 1, name: "Ada", created_at: Server::NOW, updated_at: Server::NOW)
      db[:rooms].insert(id: 1, name: "Lobby", type: "Rooms::Open", creator_id: 1, messages_count: 7, created_at: Server::NOW, updated_at: Server::NOW)
      migrate(app)
      expect(db[:sqlite_master].where(type: "trigger").where("name LIKE ?", "messages_%").select_rows(:name, :sql)).to eq(before)
      expect(db[:rooms].where(id: 1).get(:messages_count)).to eq(7)
    ensure
      db&.close
    end
  end
end
