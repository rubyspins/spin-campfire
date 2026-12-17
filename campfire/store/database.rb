# frozen_string_literal: true

require "road"
require "spin-off"
require_relative "schema"

module Campfire
  # One SQLite connection per process and thread: workers fork, so a connection is never
  # inherited, and a Spinoff connection belongs to the thread that opened it (road/threads).
  module Store
    extend self

    @pid = 0
    @dbs = {}
    @lock = Road::Lock.new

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
        opened = Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", foreign_keys: true, busy_timeout: 5000)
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
      db.run(Schema::TABLES)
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

    # Timestamps as Rails writes them: UTC, microseconds.
    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

    # A table, for Spinoff's queries. Joins and hot paths are SQL, through row and rows.
    def [](table) = db[table]

    def ids(dataset, column = :id) = dataset.select_map(column).map(&:to_i)

    def row(sql, binds) = db.fetch_all(sql, binds).first
    def rows(sql, binds) = db.fetch_all(sql, binds)
  end
end
