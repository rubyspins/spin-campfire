require "road"
require "spin-off"
require "spinoff/postgres"
require "spin_storage"
require_relative "schema"

module Campfire
  # One PostgreSQL connection per process and thread.
  module Store
    extend self

    @pid = 0
    @dbs = {}
    @lock = Road::Lock.new
    ARG = Spinoff::ARG
    LIST = Spinoff::LIST

    def path = ENV.fetch("DATABASE_PATH", "postgres://localhost/campfire")
    def close = @lock.synchronize { @dbs.delete(Road.thread_id)&.close }
    def make_directory(dir) = SpinStorage.make_dir(dir)

    # SQLite lets one writer in at a time and the code relies on it: it looks, then writes. Here
    # writers that give the same name take turns.
    def write(name = "campfire")
      db.transaction do
        db.single_value("SELECT pg_advisory_xact_lock(hashtext(?))", [name])
        yield
      end
    end

    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
    def [](table) = db[table]
    def ids(dataset, column = :id) = dataset.select_map(column).map(&:to_i)

    def db
      id = Road.thread_id
      @lock.synchronize do
        if @pid != Process.pid
          @dbs = {}
          @pid = Process.pid
        end
        return @dbs[id] if @dbs.key?(id)

        Road.finished_threads(@dbs.keys).each { |gone| @dbs.delete(gone)&.close }
        @dbs[id] = Spinoff.postgres(path)
      end
    end

    # The migrator and the app may start together, so they take turns.
    def prepare
      write do
        db.run(Schema::SEARCH)
        db.run(Schema::TABLES)
        db.run(Schema::INDEXES)
        db.run(Schema::TRIGGERS)
      end
      close
    end
  end

  # An Integer that changes with every commit, for the caches. PostgreSQL's snapshot names the
  # transactions a new query would see, so two equal ones see the same rows.
  class DataVersion
    def initialize
      @lock = Road::Lock.new
      @db = nil
      @pid = 0
    end

    def version
      @lock.synchronize do
        if @pid != Process.pid
          @db = Spinoff.postgres(Store.path)
          @pid = Process.pid
        end
        @db.single_value("SELECT pg_current_snapshot()::text", []).hash
      end
    end
  end
end
