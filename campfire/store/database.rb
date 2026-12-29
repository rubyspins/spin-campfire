require "road"
require "spin-off"
require "spinoff/connections"
require "spin_storage"
require_relative "postgres"
require_relative "sqlite"

module Campfire
  # The SQLite file or PostgreSQL URL in DATABASE_PATH.
  module Store
    extend self

    @connections = nil
    @lock = Road::Lock.new
    ARG = Spinoff::ARG
    LIST = Spinoff::LIST
    SQLITE = SQLite.new
    POSTGRES = Postgres.new

    def path = ENV.fetch("DATABASE_PATH", "storage/db/production.sqlite3")
    def postgres?(url = path) = url.start_with?("postgres://", "postgresql://")
    def backend = postgres? ? POSTGRES : SQLITE

    def prepare
      url = path
      postgres?(url) ? POSTGRES.prepare(url) : SQLITE.prepare(url)
    end

    # What the caches check: it changes when anyone commits.
    def data_version
      url = path
      postgres?(url) ? POSTGRES.data_version(url) : SQLITE.data_version(url)
    end

    def close = connections.close
    def make_directory(dir) = SpinStorage.make_dir(dir)

    # This thread's connection, or within write the one being written on.
    def db = connections.db

    # The code looks and then writes, so writers that give the same name take turns.
    def write(name = "campfire") = connections.write(name) { yield }

    def connections
      @lock.lock
      begin
        current = @connections
        url = path
        if current && current.path == url
          current
        else
          use_postgres = postgres?(url)
          @connections = Spinoff::Connections.new(url) do |conn_url, write_lock|
            use_postgres ? POSTGRES.connect(conn_url) : SQLITE.connect(conn_url, write_lock)
          end
        end
      ensure
        @lock.unlock
      end
    end

    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
    def [](table) = db[table]
    def ids(dataset, column = :id) = dataset.select_map(column).map(&:to_i)
  end
end
