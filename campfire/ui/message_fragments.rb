require "spin_memo"

module Campfire
  module UI
    # Reuse a message across page-cache invalidations, keyed by render inputs.
    module MessageFragments
      extend self

      COUNT = 256
      MAX_BYTES = 8 * 1024
      KEPT = SpinMemo::Slots.new(COUNT, bytes: MAX_BYTES)

      def render(messages, base_url)
        KEPT.batch do |batch|
          messages.map do |message|
            next yield message unless reusable?(message)

            batch.fetch(message.id, inputs(message, base_url)) { yield message }
          end.join
        end
      end

      private

      def reusable?(message)
        !message.room.direct? && !message.attachment && message.boosts.empty? && !message.body.include?("<action-text-attachment")
      end

      def inputs(message, base_url)
        author = message.creator
        [base_url, message.client_message_id, message.created_at, message.updated_at, message.body, message.plain_text,
         author.id.to_s, author.name, author.bio, author.updated_at, message.room.id.to_s, message.room.name]
      end
    end
  end
end
