require "road"
require "spin-off"
require "spin_storage"
require_relative "schema"
require_relative "upstream"

module Campfire
  # One SQLite connection per process and thread.
  module Store
    extend self

    @pid = 0
    @dbs = {}
    @lock = Road::Lock.new
    WRITES = Mutex.new
    ARG = Spinoff::ARG

    def path = ENV.fetch("DATABASE_PATH", "storage/db/production.sqlite3")
    def close = @lock.synchronize { @dbs.delete(Road.thread_id)&.close }
    def make_directory(dir) = SpinStorage.make_dir(dir)
    def write = db.transaction(immediate: true) { yield }
    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
    def [](table) = db[table]
    def ids(dataset, column = :id) = dataset.select_map(column).map(&:to_i)
    def among(column) = Spinoff.lit("#{column} IN (SELECT value FROM json_each(?))", ARG)
    def id_list(ids) = "[#{ids.map(&:to_i).join(",")}]"

    def db
      id = Road.thread_id
      @lock.synchronize do
        if @pid != Process.pid
          @dbs = {}
          @pid = Process.pid
        end
        return @dbs[id] if @dbs.key?(id)

        Road.finished_threads(@dbs.keys).each { |gone| @dbs.delete(gone)&.close }
        @dbs[id] = Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", foreign_keys: true, busy_timeout: 5000, write_lock: WRITES)
      end
    end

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
  end
end
