# frozen_string_literal: true

require "bcrypt"
require "fileutils"
require "net/http"
require "socket"
require "sqlite3"
require "tmpdir"

# One app process with two workers and a seeded database, shared by every test file.
module Server
  ROOT = File.expand_path("../..", __dir__)
  COMMAND = {"native" => "build/bin/campfire", "cruby" => "bin/campfire-cruby"}.fetch(ENV.fetch("CAMPFIRE_RUNTIME", "cruby"))
  PASSWORD = "secret123456"
  NOW = "2026-01-01 00:00:00.000000"
  JOIN_CODE = "join-test-code"

  # Another app process on an empty database, for the first run.
  class Fresh
    attr_reader :port, :pid, :db, :storage_dir

    def initialize(**env)
      @dir = Dir.mktmpdir("campfire")
      @storage_dir = "#{@dir}/files"
      @port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
      env = {"DATABASE_PATH" => "#{@dir}/campfire.sqlite3", "STORAGE_PATH" => @storage_dir, "SECRET_KEY_BASE" => "s" * 64,
             "PORT" => @port.to_s, "BIND" => "127.0.0.1", "WORKERS" => "2", "THREADS" => "4",
             "SPINEL_FIBER_STACK" => "1M"}.merge(env)
      @log = {out: ["#{@dir}/log", "a"], err: %i[child out], chdir: ROOT}
      system(env, "#{ROOT}/#{COMMAND}", "migrate", **@log) or abort "migrate failed:\n#{log}"
      @db = SQLite3::Database.new(env["DATABASE_PATH"])
      @db.busy_timeout = 5000
      @env = env
    end

    def start
      @pid = spawn(@env, "#{ROOT}/#{COMMAND}", **@log)
      200.times { up? ? return : sleep(0.05) }
      abort "server did not start:\n#{log}"
    end

    def stop
      Process.kill("TERM", @pid)
      Process.wait(@pid)
      @db.close
      FileUtils.rm_rf(@dir)
    end

    def log = File.read("#{@dir}/log")
    # The processes that serve requests. Road forks them before its jobs process.
    def workers = `pgrep -P #{@pid}`.split.sort_by(&:to_i).first(@env["WORKERS"].to_i)

    private

    def up?
      Net::HTTP.get_response("127.0.0.1", "/up", @port).code == "200"
    rescue SystemCallError
      false
    end
  end

  class << self
    def start
      @app = Fresh.new("DISABLE_SSL" => "true")
      seed
      @app.start
    end

    def stop = @app.stop
    def port = @app.port
    def pid = @app.pid
    def db = @app.db
    def storage_dir = @app.storage_dir
    def log = @app.log
    def workers = @app.workers

    # Ada is in both rooms, Eve only in Lobby.
    def seed
      digest = BCrypt::Password.create(PASSWORD, cost: 5).to_s
      [[1, "Ada"], [2, "Eve"]].each do |id, name|
        insert(:users, id: id, name: name, email_address: "#{name.downcase}@example.test", password_digest: digest)
      end
      [[1, "Private", "Rooms::Closed"], [2, "Lobby", "Rooms::Open"]].each do |id, name, type|
        insert(:rooms, id: id, name: name, type: type, creator_id: 1)
      end
      [[1, 1], [2, 1], [2, 2]].each { |room, user| insert(:memberships, room_id: room, user_id: user) }
      insert(:accounts, name: "Campfire", join_code: JOIN_CODE)
    end

    def insert(table, **values)
      values = {created_at: NOW, updated_at: NOW}.merge(values)
      db.execute("INSERT INTO #{table} (#{values.keys.join(", ")}) VALUES (#{(["?"] * values.size).join(", ")})", values.values)
      db.last_insert_row_id
    end
  end
end
