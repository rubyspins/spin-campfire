module Campfire
  module Store
    # Upstream Campfire's migrations after 90b3300, up to ddd7a00.
    module Upstream
      extend self

      LAST_TRACKED = "20251212154340"
      VERSIONS = %w[20261004225000 20261005022000 20261007190000 20261201150000 20261203200000 20261204130000 20261205120000
                    20261209120000].freeze
      COUNT_TRIGGERS = %w[messages_ai_rooms_messages_count messages_ad_rooms_messages_count messages_au_rooms_messages_count].freeze
      COUNT_BACKFILL = "UPDATE rooms SET messages_count = (SELECT COUNT(*) FROM messages WHERE messages.room_id = rooms.id)"
      COUNT_CREATE = <<~SQL
        CREATE TRIGGER messages_ai_rooms_messages_count AFTER INSERT ON messages BEGIN UPDATE rooms SET messages_count = messages_count + 1 WHERE id = NEW.room_id; END;
        CREATE TRIGGER messages_ad_rooms_messages_count AFTER DELETE ON messages BEGIN UPDATE rooms SET messages_count = messages_count - 1 WHERE id = OLD.room_id; END;
        CREATE TRIGGER messages_au_rooms_messages_count AFTER UPDATE OF room_id ON messages WHEN OLD.room_id IS NOT NEW.room_id BEGIN UPDATE rooms SET messages_count = messages_count - 1 WHERE id = OLD.room_id; UPDATE rooms SET messages_count = messages_count + 1 WHERE id = NEW.room_id; END;
      SQL

      def upgrade(db)
        db.transaction(immediate: true) do
          done = db[:schema_migrations].select_map(:version).map(&:to_s)
          if db.fetch_all("SELECT 1 FROM pragma_table_info('rooms') WHERE name = 'messages_count'", []).empty?
            db.run('ALTER TABLE "rooms" ADD "messages_count" integer DEFAULT 0 NOT NULL')
          end
          db.run("UPDATE users SET email_address = NULL WHERE email_address = ''") unless done.include?("20261201150000")
          unless done.include?("20261205120000")
            db.run("DELETE FROM webhooks WHERE url IS NULL OR TRIM(url, ' ' || char(9) || char(10) || char(13)) = ''")
          end
          email_columns(db)
          count_triggers(db)
          if done.include?(LAST_TRACKED)
            db.run("INSERT OR IGNORE INTO schema_migrations (version) VALUES #{VERSIONS.map { |v| "('#{v}')" }.join(", ")}")
          end
        end
      end

      # Rails starts everyone's digests from the upgrade, so nobody gets one at once.
      def email_columns(db)
        names = db.fetch_values("SELECT name FROM pragma_table_info('users')", []).flatten.map(&:to_s)
        Schema::USER_COLUMNS.each { |name, type| db.run(%(ALTER TABLE "users" ADD "#{name}" #{type})) unless names.include?(name) }
        db.run("UPDATE users SET digested_at = CURRENT_TIMESTAMP") unless names.include?("digested_at")
        db.run(Schema::USER_INDEX)
      end

      def count_triggers(db)
        names = db[:sqlite_master].where(type: "trigger").select_map(:name).map(&:to_s)
        return if COUNT_TRIGGERS.all? { |name| names.include?(name) }

        COUNT_TRIGGERS.each { |name| db.run("DROP TRIGGER IF EXISTS #{name}") }
        db.run(COUNT_BACKFILL)
        db.run(COUNT_CREATE)
      end
    end
  end
end
