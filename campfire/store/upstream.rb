# frozen_string_literal: true

module Campfire
  module Store
    # Upstream Campfire's migrations after 90b3300, up to b48ff19, run on a database at 90b3300
    # the way Rails would run them, so the same volume opens in either app. Each step is safe to
    # repeat. Their versions are recorded only in a database that Rails tracks.
    module Upstream
      extend self

      LAST_TRACKED = "20251212154340"
      VERSIONS = %w[20261004225000 20261005022000 20261007190000 20261201150000 20261203200000 20261204130000
        20261205120000].freeze
      BLANK_EMAILS = "20261201150000"
      BLANK_WEBHOOKS = "20261205120000"

      # Rails' Room::MessagesCount: SQLite keeps rooms.messages_count for every writer, this app's
      # included. Same names and SQL as Rails, so each app sees the other's triggers as installed.
      COUNT_TRIGGERS = %w[messages_ai_rooms_messages_count messages_ad_rooms_messages_count
        messages_au_rooms_messages_count].freeze
      COUNT_BACKFILL = "UPDATE rooms SET messages_count = (SELECT COUNT(*) FROM messages WHERE messages.room_id = rooms.id)"
      COUNT_CREATE = <<~'SQL'
        CREATE TRIGGER messages_ai_rooms_messages_count AFTER INSERT ON messages
        BEGIN
          UPDATE rooms SET messages_count = messages_count + 1 WHERE id = NEW.room_id;
        END;
        CREATE TRIGGER messages_ad_rooms_messages_count AFTER DELETE ON messages
        BEGIN
          UPDATE rooms SET messages_count = messages_count - 1 WHERE id = OLD.room_id;
        END;
        CREATE TRIGGER messages_au_rooms_messages_count AFTER UPDATE OF room_id ON messages
        WHEN OLD.room_id IS NOT NEW.room_id
        BEGIN
          UPDATE rooms SET messages_count = messages_count - 1 WHERE id = OLD.room_id;
          UPDATE rooms SET messages_count = messages_count + 1 WHERE id = NEW.room_id;
        END;
      SQL

      def upgrade(db)
        db.transaction(immediate: true) do
          done = db.fetch_all("SELECT version FROM schema_migrations", []).map { |row| row["version"].to_s }
          unless column?(db, "rooms", "messages_count")
            db.run('ALTER TABLE "rooms" ADD "messages_count" integer DEFAULT 0 NOT NULL')
          end
          db.run("UPDATE users SET email_address = NULL WHERE email_address = ''") unless done.include?(BLANK_EMAILS)
          unless done.include?(BLANK_WEBHOOKS)
            db.run("DELETE FROM webhooks WHERE url IS NULL OR TRIM(url, ' ' || char(9) || char(10) || char(13)) = ''")
          end
          count_triggers(db)
          if done.include?(LAST_TRACKED)
            db.run("INSERT OR IGNORE INTO schema_migrations (version) VALUES #{VERSIONS.map { |v| "('#{v}')" }.join(", ")}")
          end
        end
      end

      # As Rails' ensure!: when any trigger is missing, count again and install all three, in the
      # transaction that holds the write lock, so no message lands between the count and the triggers.
      def count_triggers(db)
        names = db.fetch_all("SELECT name FROM sqlite_master WHERE type = 'trigger'", []).map { |row| row["name"].to_s }
        return if COUNT_TRIGGERS.all? { |name| names.include?(name) }
        COUNT_TRIGGERS.each { |name| db.run("DROP TRIGGER IF EXISTS #{name}") }
        db.run(COUNT_BACKFILL)
        db.run(COUNT_CREATE)
      end

      def column?(db, table, column)
        !db.fetch_all("SELECT 1 FROM pragma_table_info('#{table}') WHERE name = '#{column}'", []).empty?
      end
    end
  end
end
