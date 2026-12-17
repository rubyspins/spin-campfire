# frozen_string_literal: true

require "spin-off"
require_relative "schema"

module Campfire
  # One SQLite connection per process. Workers fork, so a connection is never inherited.
  module Store
    @pid = 0

    def self.path = ENV.fetch("DATABASE_PATH", "storage/db/production.sqlite3")

    def self.db
      if @pid != Process.pid
        @db = Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", foreign_keys: true, busy_timeout: 5000)
        @pid = Process.pid
      end
      @db
    end

    def self.close
      @db.close
      @pid = 0
    end

    # Creates a missing schema and refreshes the index and triggers. Safe on a Rails database. Closes
    # its connection: SQLite fails with "locking protocol" in workers forked while one is open.
    def self.prepare
      make_directory(File.dirname(path))
      db.run(Schema::TABLES)
      db.run(Schema::INDEXES)
      db.run(Schema::TRIGGERS)
      close
    end

    # FileUtils.mkdir_p, without compiling all of fileutils into the native binary for it.
    def self.make_directory(dir)
      return if File.directory?(dir)
      make_directory(File.dirname(dir))
      Dir.mkdir(dir)
    rescue SystemCallError
      raise unless File.directory?(dir) # another worker made it first
    end

    # Timestamps as Rails writes them: UTC, microseconds.
    def self.now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

    def self.row(sql, binds) = db.fetch_all(sql, binds).first
    def self.rows(sql, binds) = db.fetch_all(sql, binds)
  end
end
