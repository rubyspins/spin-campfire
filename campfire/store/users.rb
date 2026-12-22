require "bcrypt"
require "securerandom"
require "spin_memo"
require_relative "database"
require_relative "read_cache"
require_relative "rooms"
require_relative "../ui/models"

module Campfire
  module Store
    # Finds the people mentioned in rich text.
    class People
      def find(id) = Users.find(id)
    end

    Credentials = Struct.new(:user_id, :digest)

    module Users
      extend self

      ACTIVE = 0
      NO_PASSWORD = "$2a$12$C6UzMDM.H6dfI/f/IKcEeO7ZBYXbmYGPBnLk5dCjbkrKNlPxQ0bWG"
      HASHING = Mutex.new
      SIGN_IN_LIMIT = 10
      SIGN_IN_PERIOD = 180
      TRIED = Spinoff[Spinoff.qualify(:campfire_sign_in_attempts, :attempts)]
      SUGGESTED = 20
      BANS = Spinoff.from(:bans).where(ip_address: ARG).query
      BY_ID = Spinoff.from(:users).where(id: ARG).query
      SESSION = Spinoff.from(:sessions).join(:users, id: :user_id).where(sessions: {token: ARG}, users: {status: ACTIVE})
        .select(users: :id, sessions: :last_active_at).query
      HOUR_AGO = SpinMemo::PerSecond.new { |now| Time.at(now - 3600).utc.strftime("%Y-%m-%d %H:%M:%S.%6N") }

      def authenticate(email, password)
        row = Store[:users].where(email_address: email, status: ACTIVE).select(:id, :password_digest).first
        digest = row.nil? ? "" : row["password_digest"].to_s
        password?(digest, password) && !row.nil? ? Credentials.new(row["id"].to_i, digest) : nil
      end

      def password?(digest, password)
        HASHING.synchronize { BCrypt::Password.new(digest.empty? ? NO_PASSWORD : digest).is_password?(password) } && !digest.empty?
      end

      def digest(password) = HASHING.synchronize { BCrypt::Password.create(password).to_s }
      def banned?(ip) = BANS.any?(Store.db, ip)
      def end_session(token) = Store[:sessions].where(token: token).delete
      def active = by_name.all.map { |row| UI::Person.from(row) }
      def by_name = Store[:users].where(status: ACTIVE).order(Spinoff.function(:lower, :name), :id)
      def session?(token) = SESSION.any?(Store.db, token)

      def create(name, email, digest, role)
        now = Store.now
        Store[:users].insert(name: name, email_address: email, password_digest: digest, role: role, status: ACTIVE, created_at: now, updated_at: now)
      end

      def join(name, email, digest)
        Store.write do
          next 0 if Store[:users].where(email_address: email).any?

          user_id = create(name, email, digest, 0)
          Rooms.join_open(user_id)
          user_id
        end
      end

      def too_many_attempts?(ip)
        period = Time.now.to_i / SIGN_IN_PERIOD
        attempts = Store.write do
          tries = Store[:campfire_sign_in_attempts]
          tries.where(Spinoff[:period] < period).delete
          tries.insert_conflict(target: [:ip_address], update: {attempts: TRIED + 1}).insert(ip_address: ip, period: period, attempts: 1)
          tries.where(ip_address: ip).get(:attempts).to_i
        end
        attempts > SIGN_IN_LIMIT
      end

      def forget_attempt(ip)
        Store[:campfire_sign_in_attempts].where(ip_address: ip).where(Spinoff[:attempts] > 0).update(attempts: Spinoff[:attempts] - 1)
      end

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

      def find(id)
        ReadCache.fetch("u:#{id}") do
          row = BY_ID.first(Store.db, id)
          if row.nil?
            nil
          else
            person = UI::Person.from(row)
            person.avatar_url
            person
          end
        end
      end

      def matching(text, room_id)
        people = by_name.where("strpos(LOWER(name), LOWER(?)) > 0", text).limit(SUGGESTED)
        people = people.where(id: Store[:memberships].where(room_id: room_id).select(:user_id)) if room_id > 0
        people.all.map { |row| UI::Person.from(row) }
      end

      def mentioned_name(sgid)
        person = find(Tokens.mentioned_user(sgid))
        person.nil? ? "" : person.name
      end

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
