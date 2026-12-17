# frozen_string_literal: true

require "json"
require "road"
require "securerandom"
require_relative "database"
require_relative "accounts"
require_relative "files"
require_relative "rooms"
require_relative "users"
require_relative "../ui/models"

module Campfire
  module Store
    # The account's settings and the people on it: profiles, roles, deactivation and bans.
    # From Rails' Account, User::Role, User::Bannable and User#deactivate.
    module Settings
      MEMBER = 0
      ADMINISTRATOR = 1
      BOT = 2
      ACTIVE = 0
      DEACTIVATED = 1
      BANNED = 2
      PAGE = 500
      SETTING = "restrict_room_creation_to_administrators"

      def self.account_id
        row = Store.row("SELECT id FROM accounts LIMIT 1", [])
        row.nil? ? 0 : row["id"].to_i
      end

      def self.rename_account(name) = touch_account("name", name)
      def self.save_custom_styles(css) = touch_account("custom_styles", css)
      def self.new_join_code = touch_account("join_code", Accounts.new_join_code)

      # Keeps any other settings Rails stored beside this one.
      def self.restrict_room_creation(on)
        row = Store.row("SELECT settings FROM accounts LIMIT 1", [])
        settings = Files.parse_metadata(row.nil? ? "" : row["settings"])
        settings[SETTING] = on
        touch_account("settings", JSON.generate(settings))
      end

      # The logo's ?v= changes with updated_at, so a new logo shows at once.
      def self.touch_account(column = "", value = "")
        now = Store.now
        if column.empty?
          Store.rows("UPDATE accounts SET updated_at = ?", [now])
        else
          Store.rows("UPDATE accounts SET #{column} = ?, updated_at = ?", [value, now])
        end
      end

      def self.touch_user(id) = Store.rows("UPDATE users SET updated_at = ? WHERE id = ?", [Store.now, id])

      # Deletes an avatar or logo and its files.
      def self.remove_attachment(record_type, record_id, name)
        blob_ids = []
        Store.db.transaction(immediate: true) do
          blob_ids = Store.rows("SELECT blob_id FROM active_storage_attachments WHERE record_type = ? AND record_id = ? AND name = ?",
            [record_type, record_id, name]).map { |row| row["blob_id"].to_i }
          Store.db[:active_storage_attachments].where(record_type: record_type, record_id: record_id, name: name).delete
        end
        Files.purge_blobs(blob_ids) unless blob_ids.empty?
      end

      def self.avatar?(user_id) = !Files.find_attached_blob("User", user_id, "avatar").nil?

      # The people the account page lists: administrators, then one page of members.
      # Administrators also see who is banned, to lift it.
      def self.administrators(include_banned)
        people("role = 1", include_banned, PAGE + 1, 0)
      end

      def self.members(include_banned, page)
        people("role = 0", include_banned, PAGE + 1, (page - 1) * PAGE)
      end

      def self.people(condition, include_banned, limit, offset)
        statuses = include_banned ? "status IN (0, 2)" : "status = 0"
        Store.rows("SELECT * FROM users WHERE #{condition} AND #{statuses} ORDER BY LOWER(name), id LIMIT ? OFFSET ?", [limit, offset])
          .map { |row| UI::Person.from(row) }
      end

      # A person's rooms for their profile, the hidden ones too, so they can show them again.
      def self.rooms(user_id, direct)
        type = direct ? "r.type = 'Rooms::Direct'" : "r.type != 'Rooms::Direct'"
        Rooms.load_all(Store.rows(Rooms::MEMBERSHIPS + "AND #{type} ORDER BY LOWER(COALESCE(r.name, '')), r.id", [user_id]))
      end

      def self.email_taken?(email, user_id)
        !Store.row("SELECT 1 AS found FROM users WHERE email_address = ? AND id != ?", [email, user_id]).nil?
      end

      # Only the columns given change. A new password ends every session but keep_token's.
      def self.update_profile(user_id, changes, digest, keep_token)
        Store.db.transaction(immediate: true) do
          now = Store.now
          changes.each { |column, value| Store.rows("UPDATE users SET #{column} = ? WHERE id = ?", [value, user_id]) }
          Store.rows("UPDATE users SET updated_at = ? WHERE id = ?", [now, user_id])
          unless digest.empty?
            Store.rows("UPDATE users SET password_digest = ? WHERE id = ?", [digest, user_id])
            Store.rows("DELETE FROM sessions WHERE user_id = ? AND token != ?", [user_id, keep_token])
          end
        end
      end

      # Whether taking user_id off the administrators would leave none who can sign in.
      def self.last_administrator?(user_id)
        row = Store.row("SELECT role, status FROM users WHERE id = ?", [user_id])
        return false if row.nil? || row["role"].to_i != ADMINISTRATOR || row["status"].to_i != ACTIVE
        Store.row("SELECT COUNT(*) AS total FROM users WHERE role = ? AND status = ?", [ADMINISTRATOR, ACTIVE])["total"].to_i <= 1
      end

      # false when the change would leave no administrator. The checks share the write lock,
      # so two administrators demoting each other at once can't both succeed.
      def self.set_role(user_id, role)
        done = false
        Store.db.transaction(immediate: true) do
          unless role == MEMBER && last_administrator?(user_id)
            Store.rows("UPDATE users SET role = ?, updated_at = ? WHERE id = ? AND role != ?", [role, Store.now, user_id, BOT])
            done = true
          end
        end
        done
      end

      # Leaves direct rooms and messages, frees the email address for someone new.
      def self.deactivate(user_id)
        done = false
        Store.db.transaction(immediate: true) do
          unless last_administrator?(user_id)
            Store.rows("DELETE FROM memberships WHERE user_id = ? AND room_id IN (SELECT id FROM rooms WHERE type != 'Rooms::Direct')", [user_id])
            %w[push_subscriptions searches sessions].each { |table| Store.rows("DELETE FROM #{table} WHERE user_id = ?", [user_id]) }
            Store.rows("UPDATE users SET status = ?, email_address = REPLACE(email_address, '@', ?), updated_at = ? WHERE id = ?",
              [DEACTIVATED, "-deactivated-#{SecureRandom.uuid}@", Store.now, user_id])
            done = true
          end
        end
        done
      end

      # Signs the person out, blocks every public address they signed in from and removes
      # their messages. Private and loopback addresses are a proxy's or a whole office's,
      # so they are left alone. false when they are the last administrator.
      def self.ban(user_id)
        allowed = false
        Store.db.transaction(immediate: true) do
          unless last_administrator?(user_id)
            now = Store.now
            Store.rows("SELECT DISTINCT ip_address FROM sessions WHERE user_id = ?", [user_id]).each do |row|
              address = row["ip_address"].to_s.strip
              next if address.empty? || Road.proxy_address?(address)
              next unless Store.row("SELECT 1 AS found FROM bans WHERE user_id = ? AND ip_address = ?", [user_id, address]).nil?
              Store.db[:bans].insert(user_id: user_id, ip_address: address, created_at: now, updated_at: now)
            end
            Store.rows("DELETE FROM sessions WHERE user_id = ?", [user_id])
            Store.rows("UPDATE users SET status = ?, updated_at = ? WHERE id = ?", [BANNED, now, user_id])
            allowed = true
          end
        end
        remove_messages(user_id) if allowed
        allowed
      end

      RECENT = 100

      # The newest messages, which open pages may show and have to drop after a ban.
      def self.recent_messages(user_id)
        Store.rows("SELECT id, room_id FROM messages WHERE creator_id = ? ORDER BY id DESC LIMIT ?", [user_id, RECENT])
      end

      # A batch per transaction, so a prolific author doesn't hold the write lock.
      def self.remove_messages(user_id)
        room_ids = []
        ids = message_ids(user_id)
        until ids.empty?
          blob_ids = []
          Store.db.transaction(immediate: true) do
            list = ids.join(",")
            blob_ids = Files.blob_ids_for_messages(ids)
            Store.rows("SELECT DISTINCT room_id FROM messages WHERE id IN (#{list})", []).each do |row|
              room_ids << row["room_id"].to_i unless room_ids.include?(row["room_id"].to_i)
            end
            Store.rows("DELETE FROM messages WHERE id IN (#{list})", [])
          end
          Files.purge_blobs(blob_ids) unless blob_ids.empty?
          ids = message_ids(user_id)
        end
        now = Store.now
        room_ids.each { |id| Store.rows("UPDATE rooms SET updated_at = ? WHERE id = ?", [now, id]) }
      end

      def self.message_ids(user_id)
        Store.rows("SELECT id FROM messages WHERE creator_id = ? ORDER BY id LIMIT ?", [user_id, Rooms::BATCH]).map { |row| row["id"].to_i }
      end

      def self.unban(user_id)
        Store.db.transaction(immediate: true) do
          Store.rows("DELETE FROM bans WHERE user_id = ?", [user_id])
          Store.rows("UPDATE users SET status = ?, updated_at = ? WHERE id = ? AND status = ?", [ACTIVE, Store.now, user_id, BANNED])
        end
      end

      # Who a session transfer link signs in: someone active who isn't a bot, or 0.
      def self.transferable(user_id)
        row = Store.row("SELECT id FROM users WHERE id = ? AND status = ? AND role != ?", [user_id, ACTIVE, BOT])
        row.nil? ? 0 : row["id"].to_i
      end
    end
  end
end
