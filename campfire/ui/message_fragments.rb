require "road/page_cache"
require_relative "models"
require_relative "rich_text"
require_relative "../tokens"

module Campfire
  module UI
    # Reuse rendered messages across page-cache invalidations, keyed by all render inputs,
    # and mark each cached fragment for Road::PageCache's spliced gzip.
    module MessageFragments
      extend self

      COUNT = 1024
      MAX_BYTES = 64 * 1024
      EMPTY_PERSON = Person.new.freeze
      EMPTY_LIST = [].freeze
      SGID = /sgid="([^"]+)"/

      Entry = Struct.new(:id, :base_url, :inputs, :version, :part_key, :html)

      @lock = Mutex.new
      @pid = Process.pid
      @seq = 0
      @slots = Array.new(COUNT)

      def render(messages, base_url)
        snap = snapshot
        writes = []
        out = messages.map { |message| emit(snap, writes, message, base_url) { yield message } }.join
        commit(writes)
        out
      end

      def clear
        @lock.synchronize { reset }
        self
      end

      private

      def snapshot
        @lock.synchronize do
          reset if @pid != Process.pid
          @slots.dup
        end
      end

      def commit(writes)
        return if writes.empty?

        @lock.synchronize do
          reset if @pid != Process.pid
          writes.each { |entry| @slots[entry.id % COUNT] = entry }
        end
      end

      def reset
        @pid = Process.pid
        @slots = Array.new(COUNT)
      end

      def next_key(id)
        seq = @lock.synchronize { @seq += 1 }
        "m#{id}:#{seq}"
      end

      def emit(snap, writes, message, base_url)
        id = message.id
        key = inputs(message, base_url)
        slot = snap[id % COUNT]
        if !slot.nil? && slot.id == id && slot.inputs == key
          return Road.page_part(slot.part_key, slot.html)
        end

        html = yield
        return html if html.bytesize > MAX_BYTES

        entry = Entry.new(id, base_url, key, -1, next_key(id), html.freeze)
        snap[id % COUNT] = entry
        writes << entry
        Road.page_part(entry.part_key, entry.html)
      end

      def inputs(message, base_url)
        author = message.creator
        room = message.room
        [base_url, message.client_message_id, message.created_at, message.updated_at, message.body, message.plain_text,
         author.id, author.name, author.bio, author.updated_at, room.id, room.display_name(EMPTY_PERSON),
         attachment_key(message.attachment), boosts_key(message.boosts), mentions_key(message.body)]
      end

      def attachment_key(file)
        file.nil? ? nil : [file.id, file.filename, file.content_type, file.width, file.height, file.preview]
      end

      def boosts_key(boosts)
        return EMPTY_LIST if boosts.empty?

        boosts.map do |boost|
          person = boost.booster
          [boost.id, boost.content, person.id, person.name, person.bio, person.updated_at]
        end
      end

      def mentions_key(body)
        return EMPTY_LIST unless body.include?("<action-text-attachment")

        found = []
        body.scan(SGID) do |match|
          id = Tokens.mentioned_user(match[0].to_s)
          person = RichText.person(id)
          found << (person.nil? ? nil : [person.id, person.name, person.bio, person.updated_at])
        end
        found
      end
    end
  end
end
