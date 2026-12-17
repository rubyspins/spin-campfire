# frozen_string_literal: true

require "bcrypt"
require "securerandom"
require_relative "database"
require_relative "rooms"
require_relative "../ui/models"

module Campfire
  module Store
    # Finds the people mentioned in rich text.
    class People
      def find(id) = Users.find(id)
    end

    module Users
      ACTIVE = 0
      # Compared when the address is unknown, so a miss costs as much as a wrong password.
      NO_PASSWORD = "$2a$12$C6UzMDM.H6dfI/f/IKcEeO7ZBYXbmYGPBnLk5dCjbkrKNlPxQ0bWG"

      def self.authenticate(email, password)
        row = Store.row("SELECT id, password_digest FROM users WHERE email_address = ? AND status = ?", [email, ACTIVE])
        digest = row.nil? ? "" : row["password_digest"].to_s
        matches = BCrypt::Password.new(digest.empty? ? NO_PASSWORD : digest).is_password?(password)
        return nil if row.nil? || digest.empty? || !matches
        row["id"].to_i
      end

      def self.digest(password) = BCrypt::Password.create(password).to_s

      # A new person's id. Call it in the transaction that adds them to rooms.
      def self.create(name, email, digest, role)
        now = Store.now
        Store.db[:users].insert(name: name, email_address: email, password_digest: digest, role: role, status: ACTIVE,
          created_at: now, updated_at: now)
      end

      # Adds a member to every open room. 0 when the email address is taken.
      def self.join(name, email, digest)
        user_id = 0
        Store.db.transaction(immediate: true) do
          if Store.row("SELECT 1 AS found FROM users WHERE email_address = ?", [email]).nil?
            user_id = create(name, email, digest, 0)
            Rooms.join_open(user_id)
          end
        end
        user_id
      end

      SIGN_IN_LIMIT = 10
      SIGN_IN_PERIOD = 180

      # Counts a sign-in attempt from ip in this three-minute period, in the database, so
      # every worker sees it. True when the address is over the limit.
      def self.too_many_attempts?(ip)
        period = Time.now.to_i / SIGN_IN_PERIOD
        attempts = 0
        Store.db.transaction(immediate: true) do
          Store.rows("DELETE FROM campfire_sign_in_attempts WHERE period < ?", [period])
          row = Store.row("INSERT INTO campfire_sign_in_attempts (ip_address, period, attempts) VALUES (?, ?, 1) " \
                          "ON CONFLICT (ip_address) DO UPDATE SET attempts = attempts + 1 RETURNING attempts", [ip, period])
          attempts = row["attempts"].to_i
        end
        attempts > SIGN_IN_LIMIT
      end

      # A successful sign-in doesn't count against the limit.
      def self.forget_attempt(ip)
        Store.rows("UPDATE campfire_sign_in_attempts SET attempts = attempts - 1 WHERE ip_address = ? AND attempts > 0", [ip])
      end

      def self.banned?(ip) = !Store.row("SELECT 1 AS found FROM bans WHERE ip_address = ? LIMIT 1", [ip]).nil?

      def self.start_session(user_id, ip, user_agent)
        token = SecureRandom.hex(32)
        now = Store.now
        Store.db[:sessions].insert(user_id: user_id, token: token, ip_address: ip, user_agent: user_agent,
          last_active_at: now, created_at: now, updated_at: now)
        token
      end

      def self.end_session(token) = Store.db[:sessions].where(token: token).delete

      # The person with this id, or nil.
      def self.find(id)
        row = Store.row("SELECT * FROM users WHERE id = ?", [id])
        row.nil? ? nil : UI::Person.from(row)
      end

      # Everyone who can still sign in, and the bots, by name.
      def self.active
        Store.rows("SELECT * FROM users WHERE status = ? ORDER BY LOWER(name), id", [ACTIVE]).map { |row| UI::Person.from(row) }
      end

      SUGGESTED = 20

      # People whose name has the typed text in it, from one room or, with 0, from all.
      def self.matching(text, room_id)
        Store.rows("SELECT * FROM users WHERE status = ? AND INSTR(LOWER(name), LOWER(?)) > 0 " \
                   "AND (? = 0 OR id IN (SELECT user_id FROM memberships WHERE room_id = ?)) ORDER BY LOWER(name), id LIMIT ?",
          [ACTIVE, text, room_id, room_id, SUGGESTED]).map { |row| UI::Person.from(row) }
      end

      # The name behind a mention's signed id, or "".
      def self.mentioned_name(sgid)
        person = find(Tokens.verify(sgid, "mention").to_i)
        person.nil? ? "" : person.name
      end

      # Whether this session still signs someone in. Doesn't count as activity.
      def self.session?(token)
        !Store.row("SELECT 1 AS found FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token = ? AND u.status = ?", [token, ACTIVE]).nil?
      end

      # The signed-in user's id, or 0. Marks the session active at most once an hour.
      def self.id_for_session(token)
        return 0 if token.empty?
        row = Store.row("SELECT u.id, s.last_active_at FROM sessions s JOIN users u ON u.id = s.user_id " \
                        "WHERE s.token = ? AND u.status = ?", [token, ACTIVE])
        return 0 if row.nil?
        hour_ago = (Time.now.utc - 3600).strftime("%Y-%m-%d %H:%M:%S.%6N")
        if row["last_active_at"].to_s < hour_ago
          now = Store.now
          Store.db[:sessions].where(token: token).update(last_active_at: now, updated_at: now)
        end
        row["id"].to_i
      end
    end
  end
end
