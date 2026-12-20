require_relative "database"
require_relative "message_rows"
require_relative "messages"

module Campfire
  module Store
    # Full-text search of the rooms a person is in, and the searches they made.
    module Searches
      extend self

      MAX_WORDS = 32

      # The words of a query, without punctuation.
      def words(query) = query.scan(/[[:word:]]+/).first(MAX_WORDS)

      # Each word is quoted, so AND, OR and NEAR are searched for instead of obeyed.
      def match_terms(query) = words(query).map { |word| %("#{word}") }.join(" ")

      # The newest 100 matches by id, oldest first, as Rails Campfire has since edaab3e: SQLite reads them
      # off the index instead of sorting every match by time.
      def search(user_id, query)
        terms = match_terms(query)
        return [] if terms.empty?

        MessageRows.present(FOUND.all(Store.db, user_id, terms))
      end

      FOUND = Messages::FULL.where(
        messages: {id: Spinoff.from(:message_search_index).join(:messages, id: :rowid).join(:memberships, room_id: :room_id)
          .where(memberships: {user_id: ARG}).where("message_search_index.body MATCH ?", ARG)
          .reverse_order(message_search_index: :rowid).limit(100).select(message_search_index: :rowid)}
      ).order(messages: :id).query

      # A trigger keeps each person's last ten.
      def record(user_id, query)
        now = Store.now
        Store.write do
          touched = Store[:searches].where(user_id: user_id, query: query).update(updated_at: now)
          Store[:searches].insert(user_id: user_id, query: query, created_at: now, updated_at: now) if touched == 0
        end
      end

      def recent(user_id)
        Store[:searches].where(user_id: user_id).reverse_order(:updated_at, :id).limit(10).select_map(:query).map(&:to_s)
      end

      def clear(user_id) = Store[:searches].where(user_id: user_id).delete
    end
  end
end
