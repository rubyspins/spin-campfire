# frozen_string_literal: true

require "bcrypt"
require "securerandom"
require_relative "database"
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

      # The signed-in user's id, or 0.
      def self.id_for_session(token)
        return 0 if token.empty?
        row = Store.row("SELECT u.id FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token = ? AND u.status = ?", [token, ACTIVE])
        row.nil? ? 0 : row["id"].to_i
      end
    end
  end
end
