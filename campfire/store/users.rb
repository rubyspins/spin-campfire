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

    # A sign-in that matched.
    class Credentials
      attr_reader :user_id, :digest

      def initialize(user_id, digest)
        @user_id = user_id
        @digest = digest
      end
    end

    module Users
      extend self

      ACTIVE = 0
      # Compared when the address is unknown, so a miss costs as much as a wrong password.
      NO_PASSWORD = "$2a$12$C6UzMDM.H6dfI/f/IKcEeO7ZBYXbmYGPBnLk5dCjbkrKNlPxQ0bWG"

      # Who the email address and password belong to, with the digest that was checked, or nil.
      def authenticate(email, password)
        row = Store[:users].where(email_address: email, status: ACTIVE).select(:id, :password_digest).first
        digest = row.nil? ? "" : row["password_digest"].to_s
        return nil unless password?(digest, password) && !row.nil?
        Credentials.new(row["id"].to_i, digest)
      end

      # Whether password matches digest. Costs as much when there's no digest.
      def password?(digest, password)
        matches = BCrypt::Password.new(digest.empty? ? NO_PASSWORD : digest).is_password?(password)
        matches && !digest.empty?
      end


      def digest(password) = BCrypt::Password.create(password).to_s

      # A new person's id. Call it in the transaction that adds them to rooms.
      def create(name, email, digest, role)
        now = Store.now
        Store[:users].insert(name: name, email_address: email, password_digest: digest, role: role, status: ACTIVE,
          created_at: now, updated_at: now)
      end

      # Adds a member to every open room. 0 when the email address is taken.
      def join(name, email, digest)
        user_id = 0
        Store.write do
          if Store[:users].where(email_address: email).empty?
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
      def too_many_attempts?(ip)
        period = Time.now.to_i / SIGN_IN_PERIOD
        attempts = 0
        Store.write do
          tries = Store[:campfire_sign_in_attempts]
          tries.where(Spinoff[:period] < period).delete
          tries.insert_conflict(target: [:ip_address], update: {attempts: Spinoff[:attempts] + 1}).insert(ip_address: ip, period: period, attempts: 1)
          attempts = tries.where(ip_address: ip).get(:attempts).to_i
        end
        attempts > SIGN_IN_LIMIT
      end

      # A successful sign-in doesn't count against the limit.
      def forget_attempt(ip)
        Store[:campfire_sign_in_attempts].where(ip_address: ip).where(Spinoff[:attempts] > 0).update(attempts: Spinoff[:attempts] - 1)
      end

      def banned?(ip) = !Store.value("SELECT 1 FROM bans WHERE ip_address = ? LIMIT 1", [ip]).nil?

      # A new session's token, or "" when user_id can't sign in any more: not active, or, given
      # the digest a sign-in checked, the password changed since. Checked under the write lock, so
      # a password change, ban or deactivation commits either before, and refuses this, or after,
      # and ends this session with the others.
      def start_session(user_id, ip, user_agent, digest = "")
        token = ""
        Store.write do
          row = Store[:users].where(id: user_id).select(:status, :password_digest).first
          if !row.nil? && row["status"].to_i == ACTIVE && (digest.empty? || row["password_digest"].to_s == digest)
            token = SecureRandom.hex(32)
            now = Store.now
            Store[:sessions].insert(user_id: user_id, token: token, ip_address: ip, user_agent: user_agent,
              last_active_at: now, created_at: now, updated_at: now)
          end
        end
        token
      end

      def end_session(token) = Store[:sessions].where(token: token).delete

      # The person with this id, or nil.
      def find(id)
        row = Store.row("SELECT * FROM users WHERE id = ? LIMIT 1", [id])
        row.nil? ? nil : UI::Person.from(row)
      end

      # Everyone who can still sign in, and the bots, by name.
      def active
        by_name.all.map { |row| UI::Person.from(row) }
      end

      def by_name = Store[:users].where(status: ACTIVE).order(Spinoff.function(:lower, :name), :id)

      SUGGESTED = 20

      # People whose name has the typed text in it, from one room or, with 0, from all.
      def matching(text, room_id)
        people = by_name.where("INSTR(LOWER(name), LOWER(?)) > 0", text).limit(SUGGESTED)
        people = people.where(id: Store[:memberships].where(room_id: room_id).select(:user_id)) if room_id > 0
        people.all.map { |row| UI::Person.from(row) }
      end

      # The name behind a mention's signed id, or "".
      def mentioned_name(sgid)
        person = find(Tokens.mentioned_user(sgid))
        person.nil? ? "" : person.name
      end

      # Whether this session still signs someone in. Doesn't count as activity.
      def session?(token)
        !Store.row("SELECT 1 AS found FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token = ? AND u.status = ?", [token, ACTIVE]).nil?
      end

      SESSION_USER = "SELECT u.id, s.last_active_at FROM sessions s JOIN users u ON u.id = s.user_id " \
                     "WHERE s.token = ? AND u.status = #{ACTIVE}"

      # The signed-in user's id, or 0. Marks the session active at most once an hour.
      def id_for_session(token)
        return 0 if token.empty?
        user_id = 0
        last_active = ""
        Store.db.each_values(SESSION_USER, [token]) do |row|
          user_id = row[0].to_i
          last_active = row[1].to_s
        end
        return 0 if user_id.zero?
        if last_active < hour_ago
          now = Store.now
          Store.execute("UPDATE sessions SET last_active_at = ?, updated_at = ? WHERE token = ?", [now, now, token])
        end
        user_id
      end

      HourAgo = Struct.new(:second, :formatted)

      def hour_ago
        sec = Time.now.to_i
        cached = Thread.current[:campfire_hour_ago]
        return cached.formatted if cached && cached.second == sec
        formatted = Time.at(sec - 3600).utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
        Thread.current[:campfire_hour_ago] = HourAgo.new(sec, formatted)
        formatted
      end
    end
  end
end
