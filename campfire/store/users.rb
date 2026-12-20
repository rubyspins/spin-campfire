require "bcrypt"
require "securerandom"
require "spin_memo"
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

      # One password at a time: Spinel's bcrypt hands back every thread's hash in the same
      # buffer, so two at once could be checked against each other's.
      HASHING = Mutex.new

      # Who the email address and password belong to, with the digest that was checked, or nil.
      def authenticate(email, password)
        row = Store[:users].where(email_address: email, status: ACTIVE).select(:id, :password_digest).first
        digest = row.nil? ? "" : row["password_digest"].to_s
        return nil unless password?(digest, password) && !row.nil?

        Credentials.new(row["id"].to_i, digest)
      end

      # Whether password matches digest. Costs as much when there's no digest.
      def password?(digest, password)
        matches = HASHING.synchronize { BCrypt::Password.new(digest.empty? ? NO_PASSWORD : digest).is_password?(password) }
        matches && !digest.empty?
      end

      def digest(password) = HASHING.synchronize { BCrypt::Password.create(password).to_s }

      # A new person's id. Call it in the transaction that adds them to rooms.
      def create(name, email, digest, role)
        now = Store.now
        Store[:users].insert(name: name, email_address: email, password_digest: digest, role: role, status: ACTIVE,
          created_at: now, updated_at: now)
      end

      # Adds a member to every open room. 0 when the email address is taken.
      def join(name, email, digest)
        Store.write do
          next 0 if Store[:users].where(email_address: email).any?

          user_id = create(name, email, digest, 0)
          Rooms.join_open(user_id)
          user_id
        end
      end

      SIGN_IN_LIMIT = 10
      SIGN_IN_PERIOD = 180

      # Counts a sign-in attempt from ip in this three-minute period, in the database, so
      # every worker sees it. True when the address is over the limit.
      def too_many_attempts?(ip)
        period = Time.now.to_i / SIGN_IN_PERIOD
        attempts = Store.write do
          tries = Store[:campfire_sign_in_attempts]
          tries.where(Spinoff[:period] < period).delete
          tries.insert_conflict(target: [:ip_address], update: {attempts: Spinoff[:attempts] + 1}).insert(ip_address: ip, period: period, attempts: 1)
          tries.where(ip_address: ip).get(:attempts).to_i
        end
        attempts > SIGN_IN_LIMIT
      end

      # A successful sign-in doesn't count against the limit.
      def forget_attempt(ip)
        Store[:campfire_sign_in_attempts].where(ip_address: ip).where(Spinoff[:attempts] > 0).update(attempts: Spinoff[:attempts] - 1)
      end

      BANS = Spinoff.from(:bans).where(ip_address: ARG).query
      def banned?(ip) = BANS.any?(Store.db, ip)

      # A new session's token, or "" when user_id can't sign in any more: not active, or, given
      # the digest a sign-in checked, the password changed since. Checked under the write lock, so
      # a password change, ban or deactivation commits either before, and refuses this, or after,
      # and ends this session with the others.
      def start_session(user_id, ip, user_agent, digest = "")
        Store.write do
          person = Store[:users].where(id: user_id, status: ACTIVE).select(:password_digest).first
          next "" if person.nil? || (!digest.empty? && person["password_digest"].to_s != digest)

          token = SecureRandom.hex(32)
          now = Store.now
          Store[:sessions].insert(user_id: user_id, token: token, ip_address: ip, user_agent: user_agent,
            last_active_at: now, created_at: now, updated_at: now)
          token
        end
      end

      def end_session(token) = Store[:sessions].where(token: token).delete

      BY_ID = Spinoff.from(:users).where(id: ARG).query

      # The person with this id, or nil.
      def find(id)
        row = BY_ID.first(Store.db, id)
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

      SESSION = Spinoff.from(:sessions).join(:users, id: :user_id).where(sessions: {token: ARG}, users: {status: ACTIVE})
        .select(users: :id, sessions: :last_active_at).query

      # Whether this session still signs someone in. Doesn't count as activity.
      def session?(token) = SESSION.any?(Store.db, token)

      HOUR_AGO = SpinMemo::PerSecond.new { |now| Time.at(now - 3600).utc.strftime("%Y-%m-%d %H:%M:%S.%6N") }

      # The signed-in user's id, or 0. Marks the session active at most once an hour.
      def id_for_session(token)
        user_id, last_active = SESSION.select_rows(Store.db, token).first
        return 0 if user_id.nil?

        if last_active.to_s < HOUR_AGO.value
          now = Store.now
          Store[:sessions].where(token: token).update(last_active_at: now, updated_at: now)
        end
        user_id.to_i
      end
    end
  end
end
