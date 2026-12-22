require "spin-off"
require "spinoff/data_version"
require "spin_storage"
require_relative "schema"
require_relative "upstream"

module Campfire
  module Store
    # What is SQLite's own: a file, which may be Rails Campfire's, full-text search and triggers.
    class SQLite
      SEARCH = "CREATE VIRTUAL TABLE IF NOT EXISTS message_search_index USING fts5 (body, tokenize=porter);"

      # Written only for fresh databases so Rails won't rerun migrations against them.
      MIGRATED = <<~SQL
        INSERT OR IGNORE INTO "schema_migrations" ("version") VALUES ('20231215043540'), ('20231220143106'), ('20240110071740'), ('20240115124901'), ('20240130003150'), ('20240130213001'), ('20240131105830'), ('20240209110503'), ('20250825100957'), ('20250825100958'), ('20250825100959'), ('20251126092013'), ('20251126115722'), ('20251126130131'), ('20251212154340');
        INSERT OR IGNORE INTO "ar_internal_metadata" ("key", "value", "created_at", "updated_at") VALUES ('environment', 'production', strftime('%Y-%m-%d %H:%M:%f', 'now'), strftime('%Y-%m-%d %H:%M:%f', 'now'));
      SQL

      # Triggers mirroring Rails callbacks; recreated at boot.
      TRIGGERS = <<~SQL
        DROP TRIGGER IF EXISTS campfire_message_created; DROP TRIGGER IF EXISTS campfire_message_updated; DROP TRIGGER IF EXISTS campfire_message_deleted; DROP TRIGGER IF EXISTS campfire_boost_created; DROP TRIGGER IF EXISTS campfire_boost_deleted; DROP TRIGGER IF EXISTS campfire_message_deleting; DROP TRIGGER IF EXISTS campfire_room_deleting; DROP TRIGGER IF EXISTS campfire_search_created;
        CREATE TRIGGER campfire_message_created AFTER INSERT ON messages BEGIN
          UPDATE rooms SET updated_at = NEW.updated_at WHERE id = NEW.room_id;
          UPDATE memberships SET unread_at = NEW.created_at, updated_at = NEW.created_at WHERE room_id = NEW.room_id AND involvement != 'invisible' AND user_id != NEW.creator_id AND (connected_at IS NULL OR connected_at < strftime('%Y-%m-%d %H:%M:%f000', NEW.created_at, '-60 seconds'));
        END;
        CREATE TRIGGER campfire_message_updated AFTER UPDATE ON messages BEGIN UPDATE rooms SET updated_at = NEW.updated_at WHERE id = NEW.room_id; END;
        CREATE TRIGGER campfire_message_deleting BEFORE DELETE ON messages BEGIN DELETE FROM boosts WHERE message_id = OLD.id; DELETE FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = OLD.id; DELETE FROM active_storage_attachments WHERE record_type = 'Message' AND record_id = OLD.id; END;
        CREATE TRIGGER campfire_message_deleted AFTER DELETE ON messages BEGIN DELETE FROM message_search_index WHERE rowid = OLD.id; END;
        CREATE TRIGGER campfire_room_deleting BEFORE DELETE ON rooms BEGIN DELETE FROM memberships WHERE room_id = OLD.id; DELETE FROM messages WHERE room_id = OLD.id; END;
        CREATE TRIGGER campfire_search_created AFTER INSERT ON searches BEGIN DELETE FROM searches WHERE user_id = NEW.user_id AND id NOT IN (SELECT id FROM searches WHERE user_id = NEW.user_id ORDER BY updated_at DESC LIMIT 10); END;
        CREATE TRIGGER campfire_boost_created AFTER INSERT ON boosts BEGIN UPDATE messages SET updated_at = NEW.updated_at WHERE id = NEW.message_id; END;
      SQL

      def initialize
        @lock = Mutex.new
        @writer = nil
      end

      def connect(path, write_lock: :file)
        Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", foreign_keys: true, busy_timeout: 5000, write_lock: write_lock)
      end

      # Reading a local file takes microseconds, so the pages people open most need no thread.
      def pages_on = :loop

      # One writer at a time, so a process has one connection for it, and posts that are waiting
      # anyway share a commit.
      def write(path, _name)
        writer(path).transaction { |db| Store.on(db) { yield } }
      end

      def close = @writer&.close

      def writer(path)
        @lock.synchronize do
          current = @writer
          return current if current && current.path == path

          @writer = Spinoff::SharedWriter.new(path) { connect(path, write_lock: nil) }
        end
      end

      def data_version(path) = Spinoff::DataVersion.new { Spinoff.sqlite(path, readonly: true) }

      def files_root(path)
        dir = File.dirname(path)
        File.join(File.basename(dir) == "db" ? File.dirname(dir) : dir, "files")
      end

      def prepare(path)
        SpinStorage.make_dir(File.dirname(path))
        db = connect(path)
        fresh = !db.table_exists?(:accounts)
        db.run(Schema::TABLES)
        db.run(SEARCH)
        db.run(MIGRATED) if fresh
        Upstream.upgrade(db)
        db.run(Schema::INDEXES)
        db.run(TRIGGERS)
        db.close
      end

      # The rows of a search dataset that have every word.
      def matching(dataset) = dataset.where("message_search_index.body MATCH ?", Spinoff::ARG)
      def terms(words) = words.map { |word| %("#{word}") }.join(" ")
    end
  end
end
