require_relative "database"
require_relative "message_rows"
require_relative "messages"
require_relative "read_cache"

module Campfire
  module Store
    # Full-text search of the rooms a person is in, and the searches they made.
    module Searches
      extend self

      MAX_WORDS = 32
      IN_MY_ROOMS = Spinoff.from(:message_search_index).join(:messages, id: :rowid).join(:memberships, room_id: :room_id)
        .where(memberships: {user_id: ARG})
        .reverse_order(message_search_index: :rowid).limit(100).select(message_search_index: :rowid)
      IN_SQLITE = SQLITE.matching(IN_MY_ROOMS).query
      IN_POSTGRES = POSTGRES.matching(IN_MY_ROOMS).query

      def words(query) = query.scan(/[[:word:]]+/).first(MAX_WORDS)
      def found_ids = Store.backend.equal?(POSTGRES) ? IN_POSTGRES : IN_SQLITE
      def clear(user_id) = Store[:searches].where(user_id: user_id).delete

      def recent(user_id)
        ReadCache.fetch("sr:#{user_id}") do
          Store[:searches].where(user_id: user_id).reverse_order(:updated_at, :id).limit(10).select_map(:query).map(&:to_s)
        end
      end

      def search_ids(user_id, query)
        terms = Store.backend.terms(words(query))
        return [] if terms.empty?

        ReadCache.fetch("ss:#{user_id}:#{terms}") { found_ids.select_map(Store.db, user_id, terms).map(&:to_i).sort }
      end

      def record(user_id, query)
        now = Store.now
        Store.write do
          touched = Store[:searches].where(user_id: user_id, query: query).update(updated_at: now)
          Store[:searches].insert(user_id: user_id, query: query, created_at: now, updated_at: now) if touched == 0
        end
      end
    end
  end
end
