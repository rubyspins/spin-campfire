require "road"
require "spin-off"
require "spin_storage"
require_relative "postgres"
require_relative "sqlite"

module Campfire
  # One connection per process and thread, to the SQLite file or PostgreSQL URL in DATABASE_PATH.
  module Store
    extend self

    @pid = 0
    @dbs = {}
    @lock = Road::Lock.new
    ARG = Spinoff::ARG
    LIST = Spinoff::LIST
    SQLITE = SQLite.new
    POSTGRES = Postgres.new

    def path = ENV.fetch("DATABASE_PATH", "storage/db/production.sqlite3")
    def backend = path.start_with?("postgres://", "postgresql://") ? POSTGRES : SQLITE
    def prepare = backend.prepare(path)

    # What the caches check: it changes when anyone commits.
    def data_version = backend.data_version(path)

    def close
      @lock.synchronize { @dbs.delete(Road.thread_id)&.close }
      backend.close
    end

    def make_directory(dir) = SpinStorage.make_dir(dir)

    # The code looks and then writes, so writers that give the same name take turns.
    def write(name = "campfire") = backend.write(path, name) { yield }

    # Makes connection this thread's db while the block runs.
    def on(connection)
      id = Road.thread_id
      own = db
      return yield if own.equal?(connection)

      @lock.synchronize { @dbs[id] = connection }
      begin
        yield
      ensure
        @lock.synchronize { @dbs[id] = own }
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
        @dbs[id] = backend.connect(path)
      end
    end
  end
end
