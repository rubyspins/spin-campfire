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

      COUNT = 2048
      MAX_BYTES = 64 * 1024
      EMPTY_PERSON = Person.new.freeze
      EMPTY_LIST = [].freeze
      SGID = /sgid="([^"]+)"/

      Entry = Struct.new(:id, :base_url, :inputs, :version, :part_key, :html)
      Batch = Struct.new(:snap, :writes, :base_url, :version, :stamp)

      @lock = Mutex.new
      @pid = Process.pid
      @seq = 0
      @slots = Array.new(COUNT)

      def render(messages, base_url)
        batch = Batch.new(read_slots(messages.map(&:id)), [], base_url, -1, -1)
        out = messages.map { |message| emit(batch, message) { yield message } }.join
        commit(batch.writes)
        out
      end

      def render_ids(ids, base_url, version, loader, check_version)
        return "" if ids.empty?

        batch = Batch.new(read_slots(ids), [], base_url, version, version)
        missing = missing_ids(batch, ids)
        return fast_join(batch.snap, ids) if missing.empty?

        loaded = loader.call(missing)
        out = ids.map { |id| emit_id(batch, id, loaded) { |msg| yield msg } }.join
        batch.writes.each { |entry| entry.version = -1 } unless check_version.call == version
        commit(batch.writes)
        out
      end

      def clear
        @lock.synchronize { reset }
        self
      end

      private

      def read_slots(ids)
        @lock.synchronize do
          reset if @pid != Process.pid
          found = {}
          ids.each { |id| found[id] = @slots[id % COUNT] }
          found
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

      def fresh_slot?(batch, slot, id)
        !slot.nil? && slot.id == id && slot.base_url == batch.base_url && batch.version >= 0 && slot.version == batch.version
      end

      def missing_ids(batch, ids)
        ids.reject { |id| fresh_slot?(batch, batch.snap[id], id) }
      end

      def fast_join(snap, ids)
        ids.map do |id|
          slot = snap[id]
          Road.page_part(slot.part_key, slot.html)
        end.join
      end

      def emit_id(batch, id, loaded)
        slot = batch.snap[id]
        return Road.page_part(slot.part_key, slot.html) if fresh_slot?(batch, slot, id)

        message = loaded[id]
        return "" if message.nil?

        emit(batch, message) { yield message }
      end

      def emit(batch, message)
        id = message.id
        key = inputs(message, batch.base_url)
        slot = batch.snap[id]
        return reuse(batch, slot, key) if !slot.nil? && slot.id == id && slot.inputs == key

        html = yield
        return html if html.bytesize > MAX_BYTES

        store(batch, Entry.new(id, batch.base_url, key, batch.stamp, next_key(id), html.freeze))
      end

      def reuse(batch, slot, key)
        if batch.stamp >= 0 && slot.version != batch.stamp
          store(batch, Entry.new(slot.id, batch.base_url, key, batch.stamp, slot.part_key, slot.html))
        else
          Road.page_part(slot.part_key, slot.html)
        end
      end

      def store(batch, entry)
        batch.snap[entry.id] = entry
        batch.writes << entry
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
