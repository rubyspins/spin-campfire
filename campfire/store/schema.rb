# frozen_string_literal: true

module Campfire
  module Store
    # Campfire's own database at upstream b48ff19 (Rails schema version 2026_12_05_120000), so a
    # Rails database opens as is. upstream.rb brings an older one up to it. From
    # tobi/campfire-once-ruby-ractor, db/schema.sql and db/triggers.sql.
    module Schema
      TABLES = <<~'SQL'
        CREATE TABLE IF NOT EXISTS "accounts" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "custom_styles" text, "join_code" varchar NOT NULL, "name" varchar NOT NULL, "settings" json, "singleton_guard" integer DEFAULT 0 NOT NULL, "updated_at" datetime(6) NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS "index_accounts_on_singleton_guard" ON "accounts" ("singleton_guard");
        CREATE TABLE IF NOT EXISTS "action_text_rich_texts" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "body" text, "created_at" datetime(6) NOT NULL, "name" varchar NOT NULL, "record_id" bigint NOT NULL, "record_type" varchar NOT NULL, "updated_at" datetime(6) NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS "index_action_text_rich_texts_uniqueness" ON "action_text_rich_texts" ("record_type", "record_id", "name");
        CREATE TABLE IF NOT EXISTS "active_storage_blobs" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "byte_size" bigint NOT NULL, "checksum" varchar, "content_type" varchar, "created_at" datetime(6) NOT NULL, "filename" varchar NOT NULL, "key" varchar NOT NULL, "metadata" text, "service_name" varchar NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS "index_active_storage_blobs_on_key" ON "active_storage_blobs" ("key");
        CREATE TABLE IF NOT EXISTS "memberships" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "connected_at" datetime(6), "connections" integer DEFAULT 0 NOT NULL, "created_at" datetime(6) NOT NULL, "involvement" varchar DEFAULT 'mentions', "room_id" integer NOT NULL, "unread_at" datetime(6), "updated_at" datetime(6) NOT NULL, "user_id" integer NOT NULL);
        CREATE INDEX IF NOT EXISTS "index_memberships_on_room_id_and_created_at" ON "memberships" ("room_id", "created_at");
        CREATE UNIQUE INDEX IF NOT EXISTS "index_memberships_on_room_id_and_user_id" ON "memberships" ("room_id", "user_id");
        CREATE INDEX IF NOT EXISTS "index_memberships_on_room_id" ON "memberships" ("room_id");
        CREATE INDEX IF NOT EXISTS "index_memberships_on_user_id" ON "memberships" ("user_id");
        CREATE TABLE IF NOT EXISTS "rooms" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "creator_id" bigint NOT NULL, "name" varchar, "type" varchar NOT NULL, "updated_at" datetime(6) NOT NULL, "messages_count" integer DEFAULT 0 NOT NULL);
        CREATE TABLE IF NOT EXISTS "users" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "bio" text, "bot_token" varchar, "created_at" datetime(6) NOT NULL, "email_address" varchar, "name" varchar NOT NULL, "password_digest" varchar, "role" integer DEFAULT 0 NOT NULL, "status" integer DEFAULT 0 NOT NULL, "updated_at" datetime(6) NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS "index_users_on_bot_token" ON "users" ("bot_token");
        CREATE UNIQUE INDEX IF NOT EXISTS "index_users_on_email_address" ON "users" ("email_address");
        CREATE TABLE IF NOT EXISTS "active_storage_attachments" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "blob_id" bigint NOT NULL, "created_at" datetime(6) NOT NULL, "name" varchar NOT NULL, "record_id" bigint NOT NULL, "record_type" varchar NOT NULL, CONSTRAINT "fk_rails_c3b3935057"
      FOREIGN KEY ("blob_id")
        REFERENCES "active_storage_blobs" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_active_storage_attachments_on_blob_id" ON "active_storage_attachments" ("blob_id");
        CREATE UNIQUE INDEX IF NOT EXISTS "index_active_storage_attachments_uniqueness" ON "active_storage_attachments" ("record_type", "record_id", "name", "blob_id");
        CREATE TABLE IF NOT EXISTS "active_storage_variant_records" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "blob_id" bigint NOT NULL, "variation_digest" varchar NOT NULL, CONSTRAINT "fk_rails_993965df05"
      FOREIGN KEY ("blob_id")
        REFERENCES "active_storage_blobs" ("id")
      );
        CREATE UNIQUE INDEX IF NOT EXISTS "index_active_storage_variant_records_uniqueness" ON "active_storage_variant_records" ("blob_id", "variation_digest");
        CREATE TABLE IF NOT EXISTS "bans" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "ip_address" varchar NOT NULL, "updated_at" datetime(6) NOT NULL, "user_id" integer NOT NULL, CONSTRAINT "fk_rails_070022cd76"
      FOREIGN KEY ("user_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_bans_on_ip_address" ON "bans" ("ip_address");
        CREATE INDEX IF NOT EXISTS "index_bans_on_user_id" ON "bans" ("user_id");
        CREATE TABLE IF NOT EXISTS "boosts" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "booster_id" integer NOT NULL, "content" varchar(16) NOT NULL, "created_at" datetime(6) NOT NULL, "message_id" integer NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_3539c52d73"
      FOREIGN KEY ("message_id")
        REFERENCES "messages" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_boosts_on_booster_id" ON "boosts" ("booster_id");
        CREATE INDEX IF NOT EXISTS "index_boosts_on_message_id" ON "boosts" ("message_id");
        CREATE TABLE IF NOT EXISTS "messages" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "client_message_id" varchar NOT NULL, "created_at" datetime(6) NOT NULL, "creator_id" integer NOT NULL, "room_id" integer NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_a8db0fb63a"
      FOREIGN KEY ("room_id")
        REFERENCES "rooms" ("id")
      , CONSTRAINT "fk_rails_761a2f12b3"
      FOREIGN KEY ("creator_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_messages_on_creator_id" ON "messages" ("creator_id");
        CREATE INDEX IF NOT EXISTS "index_messages_on_room_id" ON "messages" ("room_id");
        CREATE INDEX IF NOT EXISTS "index_messages_on_room_id_and_created_at" ON "messages" ("room_id", "created_at");
        CREATE INDEX IF NOT EXISTS "index_messages_on_room_id_and_updated_at" ON "messages" ("room_id", "updated_at");
        CREATE TABLE IF NOT EXISTS "custom_emojis" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "creator_id" integer, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_3c3cea74ab"
      FOREIGN KEY ("creator_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_custom_emojis_on_creator_id" ON "custom_emojis" ("creator_id");
        CREATE UNIQUE INDEX IF NOT EXISTS "index_custom_emojis_on_name" ON "custom_emojis" ("name");
        CREATE TABLE IF NOT EXISTS "imports" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "creator_id" integer NOT NULL, "source" varchar, "status" integer DEFAULT 0 NOT NULL, "rooms_total" integer DEFAULT 0 NOT NULL, "rooms_imported" integer DEFAULT 0 NOT NULL, "failure" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_dbd835ff0a"
      FOREIGN KEY ("creator_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_imports_on_creator_id" ON "imports" ("creator_id");
        CREATE TABLE IF NOT EXISTS "import_origins" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "key" varchar NOT NULL, "record_type" varchar NOT NULL, "record_id" integer NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS "index_import_origins_on_key" ON "import_origins" ("key");
        CREATE INDEX IF NOT EXISTS "index_import_origins_on_record" ON "import_origins" ("record_type", "record_id");
        CREATE TABLE IF NOT EXISTS "push_subscriptions" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "auth_key" varchar, "created_at" datetime(6) NOT NULL, "endpoint" varchar, "p256dh_key" varchar, "updated_at" datetime(6) NOT NULL, "user_agent" varchar, "user_id" integer NOT NULL, CONSTRAINT "fk_rails_43d43720fc"
      FOREIGN KEY ("user_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "idx_on_endpoint_p256dh_key_auth_key_7553014576" ON "push_subscriptions" ("endpoint", "p256dh_key", "auth_key");
        CREATE INDEX IF NOT EXISTS "index_push_subscriptions_on_user_id" ON "push_subscriptions" ("user_id");
        CREATE TABLE IF NOT EXISTS "searches" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "query" varchar NOT NULL, "updated_at" datetime(6) NOT NULL, "user_id" integer NOT NULL, CONSTRAINT "fk_rails_e192b86393"
      FOREIGN KEY ("user_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_searches_on_user_id" ON "searches" ("user_id");
        CREATE TABLE IF NOT EXISTS "sessions" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "ip_address" varchar, "last_active_at" datetime(6) NOT NULL, "token" varchar NOT NULL, "updated_at" datetime(6) NOT NULL, "user_agent" varchar, "user_id" integer NOT NULL, CONSTRAINT "fk_rails_758836b4f0"
      FOREIGN KEY ("user_id")
        REFERENCES "users" ("id")
      );
        CREATE UNIQUE INDEX IF NOT EXISTS "index_sessions_on_token" ON "sessions" ("token");
        CREATE INDEX IF NOT EXISTS "index_sessions_on_user_id" ON "sessions" ("user_id");
        CREATE TABLE IF NOT EXISTS "webhooks" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "url" varchar, "user_id" integer NOT NULL, CONSTRAINT "fk_rails_51bf96d3bc"
      FOREIGN KEY ("user_id")
        REFERENCES "users" ("id")
      );
        CREATE INDEX IF NOT EXISTS "index_webhooks_on_user_id" ON "webhooks" ("user_id");
        CREATE VIRTUAL TABLE IF NOT EXISTS message_search_index USING fts5 (body, tokenize=porter);
        CREATE TABLE IF NOT EXISTS "schema_migrations" ("version" varchar NOT NULL PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS "ar_internal_metadata" ("key" varchar NOT NULL PRIMARY KEY, "value" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
      SQL

      # What Rails records after loading this schema into an empty database: every migration up to
      # its version, and the environment. Written only when this app made the tables, so Rails can
      # start on a database that began here (without them it reruns its first migration and fails).
      MIGRATED = <<~'SQL'
        INSERT OR IGNORE INTO "schema_migrations" ("version") VALUES ('20231215043540'), ('20231220143106'),
          ('20240110071740'), ('20240115124901'), ('20240130003150'), ('20240130213001'), ('20240131105830'),
          ('20240209110503'), ('20250825100957'), ('20250825100958'), ('20250825100959'), ('20251126092013'),
          ('20251126115722'), ('20251126130131'), ('20251212154340');
        INSERT OR IGNORE INTO "ar_internal_metadata" ("key", "value", "created_at", "updated_at")
          VALUES ('environment', 'production', strftime('%Y-%m-%d %H:%M:%f', 'now'), strftime('%Y-%m-%d %H:%M:%f', 'now'));
      SQL

      # Not in Rails' schema. The first index finds a page of a room's messages without sorting the
      # room; the second finds a retried post without reading the room. Not unique, so a database
      # that already has repeats still opens. The table counts sign-in attempts per address, where every worker sees them; Rails
      # keeps them in its cache.
      INDEXES = <<~'SQL'
        CREATE INDEX IF NOT EXISTS "campfire_messages_by_time" ON "messages" ("room_id", "created_at", "id");
        CREATE INDEX IF NOT EXISTS "campfire_messages_by_client_id" ON "messages" ("room_id", "creator_id", "client_message_id");
        CREATE TABLE IF NOT EXISTS "campfire_sign_in_attempts" ("ip_address" varchar PRIMARY KEY NOT NULL, "period" integer NOT NULL, "attempts" integer NOT NULL);
        CREATE INDEX IF NOT EXISTS "campfire_sign_in_attempts_by_period" ON "campfire_sign_in_attempts" ("period");
      SQL

      TRIGGERS = <<~'SQL'
      -- Rails does these in Ruby, one UPDATE per callback. Here SQLite runs them inside the write
      -- that causes them, in the same transaction. They mirror:
      --   Boost   belongs_to :message, touch: true
      --   Message belongs_to :room, touch: true
      --   Room#receive -> unread_memberships (every message the app creates is received)
      --   Message has_many :boosts, has_rich_text :body, has_one_attached (dependent rows; the
      --     blobs are purged later from Ruby), and its search index row
      --   Room has_many :memberships, :messages (dependent)
      --   Search after_create :trim_recent_searches (a user's 10 most recent)
      -- Parents delete their children BEFORE their own delete, so foreign keys hold throughout.
      -- Times come from the row being written (Ruby's clock, microseconds). SQLite's own clock only
      -- has milliseconds and could move updated_at backwards, so the touches on delete (boost ->
      -- message, message -> room) stay in Ruby.
      -- Recreated at every boot (DB.prepare!), so edits here reach existing databases.
      DROP TRIGGER IF EXISTS campfire_message_created;
      DROP TRIGGER IF EXISTS campfire_message_updated;
      DROP TRIGGER IF EXISTS campfire_message_deleted;
      DROP TRIGGER IF EXISTS campfire_boost_created;
      DROP TRIGGER IF EXISTS campfire_boost_deleted;
      DROP TRIGGER IF EXISTS campfire_message_deleting;
      DROP TRIGGER IF EXISTS campfire_room_deleting;
      DROP TRIGGER IF EXISTS campfire_search_created;
        CREATE TRIGGER campfire_message_created AFTER INSERT ON messages BEGIN
        UPDATE rooms SET updated_at = NEW.updated_at WHERE id = NEW.room_id;
        UPDATE memberships SET unread_at = NEW.created_at, updated_at = NEW.created_at
          WHERE room_id = NEW.room_id AND involvement != 'invisible' AND user_id != NEW.creator_id
            AND (connected_at IS NULL OR connected_at < strftime('%Y-%m-%d %H:%M:%f000', NEW.created_at, '-60 seconds'));
      END;
        CREATE TRIGGER campfire_message_updated AFTER UPDATE ON messages BEGIN
        UPDATE rooms SET updated_at = NEW.updated_at WHERE id = NEW.room_id;
      END;
        CREATE TRIGGER campfire_message_deleting BEFORE DELETE ON messages BEGIN
        DELETE FROM boosts WHERE message_id = OLD.id;
        DELETE FROM action_text_rich_texts WHERE record_type = 'Message' AND record_id = OLD.id;
        DELETE FROM active_storage_attachments WHERE record_type = 'Message' AND record_id = OLD.id;
      END;
        CREATE TRIGGER campfire_message_deleted AFTER DELETE ON messages BEGIN
        DELETE FROM message_search_index WHERE rowid = OLD.id;
      END;
        CREATE TRIGGER campfire_room_deleting BEFORE DELETE ON rooms BEGIN
        DELETE FROM memberships WHERE room_id = OLD.id;
        DELETE FROM messages WHERE room_id = OLD.id;
      END;
        CREATE TRIGGER campfire_search_created AFTER INSERT ON searches BEGIN
        DELETE FROM searches WHERE user_id = NEW.user_id AND id NOT IN
          (SELECT id FROM searches WHERE user_id = NEW.user_id ORDER BY updated_at DESC LIMIT 10);
      END;
        CREATE TRIGGER campfire_boost_created AFTER INSERT ON boosts BEGIN
        UPDATE messages SET updated_at = NEW.updated_at WHERE id = NEW.message_id;
      END;
      SQL
    end
  end
end
