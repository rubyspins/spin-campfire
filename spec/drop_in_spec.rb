require "spec_helper"
require "securerandom"

# The same storage volume moves between this app and Rails Campfire, both ways.
module DropInHelpers
  RAILS_VERSIONS = %w[20231215043540 20231220143106 20240110071740 20240115124901 20240130003150 20240130213001
                      20240131105830 20240209110503 20250825100957 20250825100958 20250825100959 20251126092013 20251126115722
                      20251126130131 20251212154340 20261004225000 20261005022000 20261007190000 20261201150000 20261203200000
                      20261204130000 20261205120000].freeze

  def upload(port, cookie, data)
    boundary = "x#{SecureRandom.hex(8)}"
    req = Net::HTTP::Post.new("/rooms/1/messages")
    req["cookie"] = cookie
    req["content-type"] = "multipart/form-data; boundary=#{boundary}"
    req.body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"message[attachment]\"; filename=\"a.txt\"\r\n" \
               "Content-Type: text/plain\r\n\r\n#{data}\r\n--#{boundary}--\r\n"
    Net::HTTP.start("127.0.0.1", port) { |http| http.request(req) }
  end
end

include DropInHelpers

describe "Replacing Rails Campfire" do
  # Without these rows Rails takes a database this app made for an empty one and its first
  # migration fails on the existing tables.
  it "records Rails' migrations in a database made here" do
    app = Server::Fresh.new
    app.start
    expect(app.db.execute("SELECT version FROM schema_migrations ORDER BY version").flatten).to eq(RAILS_VERSIONS)
    expect(app.db.execute("SELECT key, value FROM ar_internal_metadata")).to eq([%w[environment production]])
  ensure
    app&.stop
  end

  it "keeps the migrations a Rails database already has" do
    Dir.mktmpdir("campfire") do |dir|
      path = "#{dir}/production.sqlite3"
      rails = SQLite3::Database.new(path)
      rails.execute_batch(<<~SQL)
        CREATE TABLE accounts (id integer PRIMARY KEY AUTOINCREMENT NOT NULL, created_at datetime(6) NOT NULL, custom_styles text, join_code varchar NOT NULL, name varchar NOT NULL, settings json, singleton_guard integer DEFAULT 0 NOT NULL, updated_at datetime(6) NOT NULL);
        CREATE TABLE schema_migrations (version varchar NOT NULL PRIMARY KEY);
        INSERT INTO schema_migrations VALUES ('20261205120000');
      SQL
      rails.close
      env = {"DATABASE_PATH" => path, "STORAGE_PATH" => "#{dir}/files", "SECRET_KEY_BASE" => "s" * 64}
      expect(system(env, "#{Server::ROOT}/#{Server::COMMAND}", "migrate", out: File::NULL, err: File::NULL)).to be_truthy
      rails = SQLite3::Database.new(path)
      expect(rails.execute("SELECT version FROM schema_migrations")).to eq([["20261205120000"]])
      expect(rails.execute("SELECT * FROM ar_internal_metadata")).to be_empty
      rails.close
    end
  end

  # Rails Campfire's setting, with its units. 0, no limit there, keeps the default here.
  it "limits uploads by MAX_ATTACHMENT_SIZE" do
    app = Server::Fresh.new("MAX_ATTACHMENT_SIZE" => "1.5 KB", "DISABLE_SSL" => "true")
    digest = Server.db.execute("SELECT password_digest FROM users WHERE id = 1").flatten.first
    app.db.execute("INSERT INTO users (id, name, email_address, password_digest, created_at, updated_at) VALUES (1, 'Ada', 'ada@example.test', ?, ?, ?)", [digest, Server::NOW, Server::NOW])
    app.db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (1, 'Lobby', 'Rooms::Open', 1, ?, ?)", [Server::NOW, Server::NOW])
    app.db.execute("INSERT INTO memberships (room_id, user_id, created_at, updated_at) VALUES (1, 1, ?, ?)", [Server::NOW, Server::NOW])
    app.start
    login = Net::HTTP.post_form(URI("http://127.0.0.1:#{app.port}/session"), {"email_address" => "ada@example.test", "password" => Server::PASSWORD})
    cookie = login["set-cookie"].split(";").first
    room = Net::HTTP.start("127.0.0.1", app.port) { |http| http.get("/rooms/1", "cookie" => cookie) }.body
    # The composer refuses a bigger file before sending it, as Rails' does, naming the limit.
    expect(room).to include('data-composer-max-attachment-size-value="1536"')
    expect(room).to include('data-composer-max-attachment-size-label-value="1.5 KB"')
    expect(upload(app.port, cookie, "a" * 1536).code).to eq("200")
    expect(upload(app.port, cookie, "a" * 1537).code).to eq("413")
  ensure
    app&.stop
  end
end
