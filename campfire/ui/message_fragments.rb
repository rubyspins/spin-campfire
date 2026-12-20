# frozen_string_literal: true

require "road"

module Campfire
  module UI
    # Reuse a message across page-cache invalidations. A page still loads its authorized
    # rows. Compare the actual render inputs, since imports can preserve timestamps.
    class MessageFragments
      SLOTS = 256
      MAX_BYTES = 8 * 1024
      Entry = Struct.new(:key, :html)
      Update = Struct.new(:slot, :entry)
      Batch = Struct.new(:entries, :updates)
      EMPTY = Entry.new([""].drop(1).freeze, "").freeze
      NO_UPDATE = Update.new(-1, EMPTY).freeze

      def initialize
        @lock = Road::Lock.new
        @entries = Array.new(SLOTS, EMPTY)
      end

      def begin_batch
        Batch.new(@lock.synchronize { @entries.dup }, [NO_UPDATE].drop(1))
      end

      def finish_batch(batch)
        updates = batch.updates
        return if updates.empty?
        @lock.synchronize do
          updates.each { |item| @entries[item.slot] = item.entry }
        end
      end

      def lookup(batch, message, base_url)
        key = key_for(message, base_url)
        return "" if key.nil?
        entry = batch.entries[message.id % SLOTS]
        entry.key == key ? entry.html : ""
      end

      def stage(batch, message, base_url, html)
        return if html.empty?
        key = key_for(message, base_url)
        return if key.nil?
        saved = build_entry(key, html)
        batch.updates << Update.new(message.id % SLOTS, saved) if saved
      end

      def fetch(message, base_url)
        key = key_for(message, base_url)
        return yield if key.nil?

        slot = message.id % SLOTS
        entry = @lock.synchronize { @entries[slot] }
        return entry.html if entry.key == key

        html = yield
        saved = build_entry(key, html)
        @lock.synchronize { @entries[slot] = saved } if saved
        html
      end

      private

      def key_for(message, base_url)
        # These also depend on other people, file variants or embedded records.
        return nil if message.room.direct? || message.attachment || !message.boosts.empty? ||
          message.body.include?("<action-text-attachment")

        author = message.creator
        [base_url, message.id.to_s, message.client_message_id, message.created_at, message.updated_at,
          message.body, message.plain_text, author.id.to_s, author.name, author.bio, author.updated_at,
          message.room.id.to_s, message.room.name]
      end

      def build_entry(key, html)
        size = html.bytesize
        key.each { |part| size += part.bytesize }
        return nil if size > MAX_BYTES

        Entry.new(key.map { |part| part.dup.freeze }, html.freeze)
      end
    end
  end
end
