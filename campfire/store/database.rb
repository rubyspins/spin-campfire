# frozen_string_literal: true

require "road"
require "spin-off"
require_relative "schema"
require_relative "upstream"

module Campfire
  # One SQLite connection per process and thread: workers fork, so a connection is never
  # inherited, and a Spinoff connection belongs to the thread that opened it (road/threads).
  module Store
    extend self

    # Natively SQLite doesn't wait for a lock itself (see below), so the busy timeout is ours.
    BUSY_TIMEOUT = RUBY_ENGINE == "spinel" ? 0 : 5000
    BUSY_SECONDS = 5.0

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
        opened = Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", foreign_keys: true, busy_timeout: BUSY_TIMEOUT,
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
      fresh = db.fetch_all("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'accounts'", []).empty?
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
    # commits instead of each polling SQLite's lock (see below).
    def write
      db.transaction(immediate: true) { yield }
    end

    # Timestamps as Rails writes them: UTC, microseconds.
    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

    # A table, for Spinoff's queries. Joins and hot paths are SQL, through row and rows.
    def [](table) = db[table]

    def ids(dataset, column = :id) = dataset.select_map(column).map(&:to_i)

    # Ids for `IN (#{IDS})`, bound as one value. Ids written into the SQL would make each list
    # a statement of its own, which would churn Spinoff's statement cache.
    IDS = "SELECT value FROM json_each(?)"
    def id_list(ids) = "[#{ids.map(&:to_i).join(",")}]"

    def row(sql, binds) = db.fetch_all(sql, binds).first
    def rows(sql, binds) = db.fetch_all(sql, binds)
    def value(sql, binds = []) = db.single_value(sql, binds)
    def execute(sql, binds = []) = db.write(sql, binds)
  end
end

# Natively a query runs in a blocking call that holds its worker thread, and Spinel keeps a
# started Ruby thread on one worker. SQLite's own busy wait then stalls every request thread
# on that worker, the one holding the lock among them, until the timeout fails the waiter
# with "database is locked". So a statement that finds the database locked outside a
# transaction, BEGIN IMMEDIATE included, waits here in Ruby, where sleep lets the others run.
if RUBY_ENGINE == "spinel"
  module CampfireSQLiteBusy
    ffi_lib "sqlite3"
    ffi_func :sqlite3_errcode, [:long], :int
    ffi_func :sqlite3_get_autocommit, [:long], :int
    ffi_func :sqlite3_reset, [:long], :int # keeps the bindings, unlike Spinoff's reset

    def self.busy?(db) = (CampfireSQLiteBusy.sqlite3_errcode(db) & 0xff) == 5 && CampfireSQLiteBusy.sqlite3_get_autocommit(db) == 1
    def self.deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + Campfire::Store::BUSY_SECONDS
    def self.past?(deadline) = Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end

  module Spinoff
    class SQLite
      def exec(sql)
        deadline = 0.0
        while SpinoffSQL.spinoff_db_exec(@db, sql) != 0
          busy = sql.start_with?("BEGIN") && CampfireSQLiteBusy.busy?(@db)
          deadline = CampfireSQLiteBusy.deadline if busy && deadline == 0.0
          raise Spinoff::SQLiteError.for(SpinoffSQL.spinoff_db_errmsg(@db)) if !busy || CampfireSQLiteBusy.past?(deadline)
          sleep 0.002
        end
        self
      end

      class Statement
        def step
          deadline = 0.0
          while (rc = SpinoffSQL.spinoff_st_step(@st)) < 0
            busy = CampfireSQLiteBusy.busy?(@db)
            deadline = CampfireSQLiteBusy.deadline if busy && deadline == 0.0
            raise Spinoff::SQLiteError.for(SpinoffSQL.spinoff_db_errmsg(@db)) if !busy || CampfireSQLiteBusy.past?(deadline)
            CampfireSQLiteBusy.sqlite3_reset(@st)
            sleep 0.002
          end
          rc == 1
        end
      end
    end
  end
end
