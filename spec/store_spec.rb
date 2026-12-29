require "spec_helper"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/jobs/webhooks"
require_relative "../campfire/store/bots"
require_relative "../campfire/store/messages"
require_relative "../campfire/store/searches"

# Spinoff caches prepared statements by SQL text. A query with ids
# written into its SQL was a new statement for each page of messages, so a worker's memory
# grew with every message posted or page shown, by gigabytes under load.
module StoreHelpers
  def statements = Campfire::Store.db.instance_variable_get(:@statements).size

  def plan(query)
    return Server.db.fetch_values("EXPLAIN QUERY PLAN #{query.sql.tr("?", "1")}").map(&:last).join("\n") unless Server.postgres?

    # With table scans priced out, a plan that still has one had no index to go by.
    db = Server.db
    db.run("SET enable_seqscan = off")
    db.connection.raw.exec("EXPLAIN (GENERIC_PLAN) #{db.dialect.translate_sql(db.dialect.list_sql(query.sql))}").values.join("\n")
  end
end

include StoreHelpers

describe "Store" do
  it "reuses its statements for a new page of messages" do
    old_path = ENV.fetch("DATABASE_PATH", nil)
    ENV["DATABASE_PATH"] = Server.db_path
    ada = sign_in("ada")
    post("/rooms/1/messages", { "message[body]" => "<p>first</p>" }, as: ada)
    Campfire::Store::Messages.last_page(1)
    cached = statements
    post("/rooms/1/messages", { "message[body]" => "<p>second</p>" }, as: ada)
    expect(Campfire::Store::Messages.last_page(1).last.body).to eq("<p>second</p>")
    expect(statements).to eq(cached)
  ensure
    Campfire::Store.close
    ENV["DATABASE_PATH"] = old_path
  end

  # Every post looks for a retry inside its write transaction, so reading the whole room
  # there made posting slower as the room grew.
  it "finds a retry without reading the room" do
    expect(plan(Campfire::Store::Messages::RETRY)).to match(/Index.* campfire_messages_by_client_id/i)
  end

  # What runs for a request or a message goes by an index. A list of ids is a scan of json_each.
  it "goes by an index in every kept query" do
    modules = [Campfire::Store::Rooms, Campfire::Store::Messages, Campfire::Store::MessageRows, Campfire::Store::Searches, Campfire::Store::Users, Campfire::Store::Files, Campfire::Store::Bots,
               Campfire::Jobs::WebhookQueue, Campfire::Jobs::PushQueue, Campfire::Jobs::WebhookDelivery, Campfire::Jobs::PushDelivery]
    queries = modules.flat_map { |mod| mod.constants.map { |name| ["#{mod}::#{name}", mod.const_get(name)] } }
    queries.select! { |_name, query| query.is_a?(Spinoff::Query) }
    expect(queries.size).to(be > 20)
    queries.each do |name, query|
      next if name.end_with?("::STRANGERS", "::DIRECT_OF") # everyone, and every direct room

      next if name.end_with?(Server.postgres? ? "::IN_SQLITE" : "::IN_POSTGRES")

      expect(plan(query).lines.grep(Server.postgres? ? /Seq Scan/ : /SCAN (?!json_each|message_search_index|_spinoff_union)/)).to(be_empty, name)
    end
  end

  it "lets threads take turns writing, and a nested write join" do
    old_path = ENV.fetch("DATABASE_PATH", nil)
    ENV["DATABASE_PATH"] = Server.db_path
    Server.db.create_table(:store_test_writes) { |t| t.integer :n }
    threads = Array.new(4) do |t|
      Thread.new do
        10.times { |n| Campfire::Store.write { Campfire::Store.db.write("INSERT INTO store_test_writes VALUES (?)", [(t * 10) + n]) } }
      ensure
        Campfire::Store.close
      end
    end
    threads.each(&:join)
    Campfire::Store.write do
      Campfire::Store.db.write("INSERT INTO store_test_writes VALUES (?)", [40])
      Campfire::Store.write { Campfire::Store.db.write("INSERT INTO store_test_writes VALUES (?)", [41]) }
    end
    expect(Server.db[:store_test_writes].order(:n).select_map(:n)).to eq((0..41).to_a)
  ensure
    Campfire::Store.close
    ENV["DATABASE_PATH"] = old_path
    Server.db.run("DROP TABLE IF EXISTS store_test_writes")
  end

  it "reuses connections for the same path and replaces them when DATABASE_PATH changes" do
    old_path = ENV.fetch("DATABASE_PATH", nil)
    ENV["DATABASE_PATH"] = Server.db_path
    first = Campfire::Store.connections
    expect(first).to be_a(Spinoff::Connections)
    expect(Campfire::Store.connections).to equal(first)
    expect(Campfire::Store.data_version).to be_a(Spinoff::DataVersion)

    ENV["DATABASE_PATH"] = "#{Server.db_path}.other"
    second = Campfire::Store.connections
    expect(second).to be_a(Spinoff::Connections)
    expect(second).not_to equal(first)
    expect(second.path).to eq("#{Server.db_path}.other")
  ensure
    Campfire::Store.close
    ENV["DATABASE_PATH"] = old_path
  end

  it "caches reads in ReadCache until the database version advances" do
    old_path = ENV.fetch("DATABASE_PATH", nil)
    ENV["DATABASE_PATH"] = Server.db_path
    first_version = Campfire::Store::ReadCache.version
    expect(first_version).to be_a(Integer)

    calls = 0
    expect(Campfire::Store::ReadCache.fetch("store-spec:key") { calls += 1 }).to eq(1)
    expect(Campfire::Store::ReadCache.fetch("store-spec:key") { calls += 1 }).to eq(1)

    Server.db.create_table(:read_cache_test_bump) { |t| t.integer :n }
    expect(Campfire::Store::ReadCache.version).not_to eq(first_version)
    expect(Campfire::Store::ReadCache.fetch("store-spec:key") { calls += 1 }).to eq(2)
  ensure
    Campfire::Store.close
    ENV["DATABASE_PATH"] = old_path
    Server.db.run("DROP TABLE IF EXISTS read_cache_test_bump")
  end

  it "reads sizes as Rails writes them" do
    require_relative "../campfire/sizes"
    { 1 => "1 Byte", 900 => "900 Bytes", 1536 => "1.5 KB", 321_536 => "314 KB", 25 * 1024 * 1024 => "25 MB",
     11_010_048 => "10.5 MB", 1_610_612_736 => "1.5 GB" }.each do |bytes, label|
      expect(Campfire::Sizes.human_size(bytes)).to eq(label)
    end
  end
end
