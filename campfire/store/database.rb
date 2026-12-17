# frozen_string_literal: true

require "spin-off"
require "fileutils"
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
      FileUtils.mkdir_p(File.dirname(path))
      db.run(Schema::TABLES)
      db.run(Schema::INDEXES)
      db.run(Schema::TRIGGERS)
      close
    end

    # Timestamps as Rails writes them: UTC, microseconds.
    def self.now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

    def self.row(sql, binds) = db.fetch_all(sql, binds).first
    def self.rows(sql, binds) = db.fetch_all(sql, binds)
  end
end
