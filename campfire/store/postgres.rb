require "spin-off"
require "spinoff/data_version"
require "spinoff/postgres"
require_relative "schema"

module Campfire
  module Store
    # What is PostgreSQL's own: a server, its names for the types, full-text search and triggers.
    class Postgres
      # English stems without stop words, as SQLite's porter tokenizer finds them.
      SEARCH = <<~SQL
        DO $$ BEGIN
          IF NOT EXISTS (SELECT 1 FROM pg_ts_config WHERE cfgname = 'campfire') THEN
            CREATE TEXT SEARCH DICTIONARY campfire_stem (TEMPLATE = snowball, LANGUAGE = english);
            CREATE TEXT SEARCH CONFIGURATION campfire (COPY = simple);
            ALTER TEXT SEARCH CONFIGURATION campfire ALTER MAPPING FOR asciiword, asciihword, hword_asciipart, word, hword, hword_part WITH campfire_stem;
          END IF;
        END $$;
        CREATE TABLE IF NOT EXISTS message_search_index (rowid bigint PRIMARY KEY, body text, terms tsvector GENERATED ALWAYS AS (to_tsvector('campfire', coalesce(body, ''))) STORED);
        CREATE INDEX IF NOT EXISTS message_search_index_terms ON message_search_index USING gin (terms);
      SQL

      # Triggers mirroring Rails callbacks; recreated at boot.
      TRIGGERS = <<~SQL
        CREATE OR REPLACE FUNCTION campfire_message_created() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          UPDATE rooms SET updated_at = NEW.updated_at, messages_count = messages_count + 1 WHERE id = NEW.room_id;
          UPDATE memberships SET unread_at = NEW.created_at, updated_at = NEW.created_at WHERE room_id = NEW.room_id AND involvement != 'invisible' AND user_id != NEW.creator_id AND (connected_at IS NULL OR connected_at < NEW.created_at - interval '60 seconds');
          RETURN NULL;
        END $$;
        CREATE OR REPLACE FUNCTION campfire_message_updated() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          UPDATE rooms SET updated_at = NEW.updated_at WHERE id = NEW.room_id;
          IF OLD.room_id IS DISTINCT FROM NEW.room_id THEN
            UPDATE rooms SET messages_count = messages_count - 1 WHERE id = OLD.room_id;
            UPDATE rooms SET messages_count = messages_count + 1 WHERE id = NEW.room_id;
          END IF;
          RETURN NULL;
        END $$;
        CREATE OR REPLACE FUNCTION campfire_message_deleting() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          DELETE FROM email_notifications WHERE message_id = OLD.id;
          DELETE FROM boosts WHERE message_id = OLD.id;
          DELETE FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = OLD.id;
          DELETE FROM active_storage_attachments WHERE record_type = 'Message' AND record_id = OLD.id;
          DELETE FROM message_search_index WHERE rowid = OLD.id;
          RETURN OLD;
        END $$;
        CREATE OR REPLACE FUNCTION campfire_message_deleted() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          -- A room deleting its messages is going away itself, and PostgreSQL refuses to change it here.
          IF pg_trigger_depth() = 1 THEN UPDATE rooms SET messages_count = messages_count - 1 WHERE id = OLD.room_id; END IF;
          RETURN NULL;
        END $$;
        CREATE OR REPLACE FUNCTION campfire_room_deleting() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          DELETE FROM memberships WHERE room_id = OLD.id;
          DELETE FROM messages WHERE room_id = OLD.id;
          RETURN OLD;
        END $$;
        CREATE OR REPLACE FUNCTION campfire_search_created() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          DELETE FROM searches WHERE user_id = NEW.user_id AND id NOT IN (SELECT id FROM searches WHERE user_id = NEW.user_id ORDER BY updated_at DESC LIMIT 10);
          RETURN NULL;
        END $$;
        CREATE OR REPLACE FUNCTION campfire_boost_created() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          UPDATE messages SET updated_at = NEW.updated_at WHERE id = NEW.message_id;
          RETURN NULL;
        END $$;
        CREATE OR REPLACE TRIGGER campfire_message_created AFTER INSERT ON messages FOR EACH ROW EXECUTE FUNCTION campfire_message_created();
        CREATE OR REPLACE TRIGGER campfire_message_updated AFTER UPDATE ON messages FOR EACH ROW EXECUTE FUNCTION campfire_message_updated();
        CREATE OR REPLACE TRIGGER campfire_message_deleting BEFORE DELETE ON messages FOR EACH ROW EXECUTE FUNCTION campfire_message_deleting();
        CREATE OR REPLACE TRIGGER campfire_message_deleted AFTER DELETE ON messages FOR EACH ROW EXECUTE FUNCTION campfire_message_deleted();
        CREATE OR REPLACE TRIGGER campfire_room_deleting BEFORE DELETE ON rooms FOR EACH ROW EXECUTE FUNCTION campfire_room_deleting();
        CREATE OR REPLACE TRIGGER campfire_search_created AFTER INSERT ON searches FOR EACH ROW EXECUTE FUNCTION campfire_search_created();
        CREATE OR REPLACE TRIGGER campfire_boost_created AFTER INSERT ON boosts FOR EACH ROW EXECUTE FUNCTION campfire_boost_created();
      SQL

      def connect(path, _write_lock = nil) = Spinoff.postgres(path)

      # A page waits for the server, which must not hold up everyone else.
      def pages_on = :pool

      def data_version(path) = Spinoff::DataVersion.new { Spinoff.postgres(path) }
      def files_root(_path) = "storage/files"

      # The migrator and the app may start together, so they take turns.
      def prepare(path)
        db = connect(path)
        db.transaction do
          db.advisory_lock("campfire schema")
          db.run(SEARCH)
          db.run(translate(Schema::TABLES))
          user_columns(db)
          db.run(translate(Schema::INDEXES))
          db.run(TRIGGERS)
        end
        db.close
      end

      def user_columns(db)
        Schema::USER_COLUMNS.each { |name, type| db.run(translate(%(ALTER TABLE "users" ADD COLUMN IF NOT EXISTS "#{name}" #{type}))) }
        db.run(Schema::USER_INDEX)
      end

      def translate(sql)
        sql.gsub("integer PRIMARY KEY AUTOINCREMENT NOT NULL", "bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY")
          .gsub("datetime(6)", "timestamp(6)").gsub(/" integer\b/, "\" bigint")
      end

      # The rows of a search dataset that have every word.
      def matching(dataset) = dataset.where("message_search_index.terms @@ plainto_tsquery('campfire', ?)", Spinoff::ARG)
      def terms(words) = words.join(" ")
    end
  end
end
