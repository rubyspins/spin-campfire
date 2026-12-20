require_relative "database"
require_relative "message_rows"
require_relative "messages"

module Campfire
  module Store
    # Full-text search of the rooms a person is in, and the searches they made.
    module Searches
      extend self

      MAX_WORDS = 32
      FOUND = Messages::FULL.where(
        messages: {id: Spinoff.from(:message_search_index).join(:messages, id: :rowid).join(:memberships, room_id: :room_id)
          .where(memberships: {user_id: ARG}).where("message_search_index.body MATCH ?", ARG)
          .reverse_order(message_search_index: :rowid).limit(100).select(message_search_index: :rowid)}
      ).order(messages: :id).query

      def words(query) = query.scan(/[[:word:]]+/).first(MAX_WORDS)
      def match_terms(query) = words(query).map { |word| %("#{word}") }.join(" ")
      def recent(user_id) = Store[:searches].where(user_id: user_id).reverse_order(:updated_at, :id).limit(10).select_map(:query).map(&:to_s)
      def clear(user_id) = Store[:searches].where(user_id: user_id).delete

      def search(user_id, query)
        terms = match_terms(query)
        terms.empty? ? [] : MessageRows.present(FOUND.all(Store.db, user_id, terms))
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
