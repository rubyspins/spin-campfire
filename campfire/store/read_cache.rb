require_relative "database"

module Campfire
  module Store
    # Process-local bounded read cache emptied whenever anyone commits.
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
        @lock.lock
        source =
          begin
            reset(current) if @pid != Process.pid || @path != current
            @source ||= Store.data_version
          ensure
            @lock.unlock
          end
        source.version
      end

      def pinned
        current = version
        previous = Thread.current[:campfire_read_version]
        Thread.current[:campfire_read_version] = current
        yield current
      ensure
        Thread.current[:campfire_read_version] = previous
      end

      # before: the version the caller has read, when it is not in pinned.
      def fetch(key, before = Thread.current[:campfire_read_version] || version)
        found = read(key, before)
        return found unless found.equal?(MISS)

        value = yield
        write(key, before, version, value)
        value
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
        reset(Store.path) if @pid != Process.pid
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
        nil
      end
    end
  end
end
