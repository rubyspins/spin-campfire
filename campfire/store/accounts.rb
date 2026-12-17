# frozen_string_literal: true

require "openssl"
require "securerandom"
require_relative "database"
require_relative "rooms"
require_relative "users"
require_relative "../ui/models"

module Campfire
  module Store
    module Accounts
      ADMINISTRATOR = 1

      def self.exists? = !Store.row("SELECT 1 AS found FROM accounts LIMIT 1", []).nil?

      # Makes the account, its administrator and the first room, and returns the administrator's
      # id. 0 when an account already exists. The write lock taken at the start makes a second
      # setup wait, then see the first one's account.
      def self.set_up(name, email, digest)
        user_id = 0
        Store.db.transaction(immediate: true) do
          unless exists?
            now = Store.now
            Store.db[:accounts].insert(name: "Campfire", join_code: new_join_code, created_at: now, updated_at: now)
            user_id = Users.create(name, email, digest, ADMINISTRATOR)
            Rooms.create(Rooms::OPEN, "All Talk", user_id, [])
          end
        end
        user_id
      end

      # Whether code is the account's join code.
      def self.join_code?(code)
        row = Store.row("SELECT join_code FROM accounts LIMIT 1", [])
        return false if row.nil? || code.empty?
        expected = row["join_code"].to_s
        expected.bytesize == code.bytesize && OpenSSL.fixed_length_secure_compare(expected, code)
      end

      CODE_CHARACTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

      # Like Rails' Account::Joinable: three groups of four letters and digits.
      def self.new_join_code
        code = +""
        SecureRandom.random_bytes(12).each_byte do |byte|
          code << "-" if code.length == 4 || code.length == 9
          code << CODE_CHARACTERS[byte % 62]
        end
        code
      end

      # The single account, or a nameless default before setup.
      def self.current
        row = Store.row("SELECT name, join_code, custom_styles, settings, updated_at, " \
                        "EXISTS (SELECT 1 FROM active_storage_attachments WHERE record_type = 'Account' AND name = 'logo' AND record_id = accounts.id) AS logo " \
                        "FROM accounts LIMIT 1", [])
        return UI::Account.new if row.nil?
        account = UI::Account.new(name: row["name"].to_s, join_code: row["join_code"].to_s, custom_styles: row["custom_styles"].to_s, updated_at: row["updated_at"].to_s)
        account.logo_attached = row["logo"].to_i == 1
        settings = row["settings"].to_s
        # Forms store this as a word; Rails stores a JSON boolean.
        account.admins_create_rooms = settings.match?(/"restrict_room_creation_to_administrators"\s*:\s*"?(true|1)\b/)
        owner = Store.row("SELECT name, email_address FROM users WHERE role = 1 ORDER BY id LIMIT 1", [])
        unless owner.nil?
          account.owner_name = owner["name"].to_s
          account.owner_email = owner["email_address"].to_s
        end
        account
      end
    end
  end
end
