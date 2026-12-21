require "road/sqlite"
require_relative "database"

module Campfire
  module Store
    # Process-local bounded read cache emptied whenever SQLite's data_version moves.
    module ReadCache
      extend self

      LIMIT = 512
      MISS = Object.new.freeze

      @lock = Mutex.new
      @pid = Process.pid
      @path = ""
      @source = nil
      @seen = -1
      @entries = {}

      def version
        current = Store.path
        source = @lock.synchronize do
          if @pid != Process.pid || @path != current
            reset(current)
          end
          @source ||= Road::SQLiteVersion.new(current)
        end
        source.version
      end

      def fetch(key)
        before = version
        found = read(key, before)
        return found unless found.equal?(MISS)

        value = yield
        write(key, before, version, value)
        value
      end

      def clear
        @lock.synchronize do
          @entries = {}
          @seen = -1
        end
        self
      end

      private

      def read(key, current)
        @lock.synchronize do
          settle(current)
          @entries.key?(key) ? @entries[key] : MISS
        end
      end

      def write(key, before, after, value)
        return if before != after

        @lock.synchronize do
          settle(after)
          return if @entries.key?(key)

          @entries.shift while @entries.length >= LIMIT
          @entries[key] = value
        end
      end

      def settle(current)
        path = Store.path
        reset(path) if @pid != Process.pid || @path != path
        return if @seen == current

        @entries = {}
        @seen = current
      end

      def reset(path)
        @pid = Process.pid
        @path = path
        @source = nil
        @seen = -1
        @entries = {}
      end
    end
  end
end
