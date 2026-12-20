require "road"
require "spin-off"
require_relative "schema"
require_relative "upstream"

module Campfire
  # One SQLite connection per process and thread: workers fork, so a connection is never
  # inherited, and a Spinoff connection belongs to the thread that opened it (road/threads).
  module Store
    extend self

    @pid = 0
    @dbs = {}
    @lock = Road::Lock.new
    WRITES = Mutex.new

    def path = ENV.fetch("DATABASE_PATH", "storage/db/production.sqlite3")

    def db
      id = Road.thread_id
      @lock.synchronize do
        if @pid != Process.pid
          @dbs = {}
          @pid = Process.pid
        end
        found = @dbs[id]
        return found unless found.nil?

        Road.finished_threads(@dbs.keys).each { |gone| @dbs.delete(gone)&.close }
        opened = Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", foreign_keys: true, busy_timeout: 5000,
          write_lock: WRITES)
        @dbs[id] = opened
        opened
      end
    end

    # Closes this thread's connection.
    def close
      @lock.synchronize { @dbs.delete(Road.thread_id)&.close }
    end

    # Creates a missing schema and refreshes the index and triggers. Safe on a Rails database. Closes
    # its connection: SQLite fails with "locking protocol" in workers forked while one is open.
    def prepare
      make_directory(File.dirname(path))
      fresh = db[:sqlite_master].where(type: "table", name: "accounts").empty?
      db.run(Schema::TABLES)
      db.run(Schema::MIGRATED) if fresh
      Upstream.upgrade(db)
      db.run(Schema::INDEXES)
      db.run(Schema::TRIGGERS)
      close
    end

    # FileUtils.mkdir_p, without compiling all of fileutils into the native binary for it.
    def make_directory(dir)
      return if File.directory?(dir)

      make_directory(File.dirname(dir))
      Dir.mkdir(dir)
    rescue SystemCallError
      raise unless File.directory?(dir) # another worker made it first
    end

    # A write transaction on this thread's connection. It takes the write lock as it begins
    # (BEGIN IMMEDIATE), so it never fails halfway for want of it. A worker's threads take
    # turns at WRITES first (Spinoff's write_lock), so the next begins as soon as the last
    # commits instead of each polling SQLite's lock.
    def write
      db.transaction(immediate: true) { yield }
    end

    # Timestamps as Rails writes them: UTC, microseconds.
    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

    # A table, for Spinoff's queries. One that runs for every request or message is a constant
    # instead, its SQL written once: Spinoff.from(:users).where(id: ARG).query.
    def [](table) = db[table]

    def ids(dataset, column = :id) = dataset.select_map(column).map(&:to_i)

    ARG = Spinoff::ARG

    # A column among ids given as one value, id_list's. Ids written into the SQL would make each
    # list a statement of its own, which would churn Spinoff's statement cache.
    def among(column) = Spinoff.lit("#{column} IN (SELECT value FROM json_each(?))", ARG)
    def id_list(ids) = "[#{ids.map(&:to_i).join(",")}]"
  end
end
