require "securerandom"
require_relative "database"
require_relative "read_cache"
require_relative "rooms"
require_relative "users"
require_relative "../tokens"
require_relative "../ui/models"

module Campfire
  module Store
    module Accounts
      extend self

      CODE_CHARACTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

      def exists? = Store[:accounts].any?

      def set_up(name, email, digest)
        Store.write do
          next 0 if exists?

          now = Store.now
          Store[:accounts].insert(name: "Campfire", join_code: new_join_code, created_at: now, updated_at: now)
          user_id = Users.create(name, email, digest, UI::Person::ADMINISTRATOR)
          Rooms.create(Rooms::OPEN, "All Talk", user_id, [])
          user_id
        end
      end

      def join_code?(code)
        expected = Store[:accounts].get(:join_code).to_s
        !expected.empty? && Tokens.same?(expected, code)
      end

      def new_join_code
        code = +""
        SecureRandom.random_bytes(12).each_byte do |byte|
          code << "-" if code.length == 4 || code.length == 9
          code << CODE_CHARACTERS[byte % 62]
        end
        code
      end

      def current
        ReadCache.fetch("a") { load_current }
      end

      private

      def load_current
        row = Store[:accounts].first or return UI::Account.new

        account = UI::Account.new(name: row["name"].to_s, join_code: row["join_code"].to_s,
          custom_styles: row["custom_styles"].to_s, updated_at: row["updated_at"].to_s)
        account.logo_attached = Store[:active_storage_attachments].where(record_type: "Account", record_id: row["id"].to_i, name: "logo").any?
        account.admins_create_rooms = row["settings"].to_s.match?(/"restrict_room_creation_to_administrators"\s*:\s*"?(true|1)\b/)
        add_owner(account)
      end

      def add_owner(account)
        owner = Store[:users].where(role: UI::Person::ADMINISTRATOR).order(:id).select(:name, :email_address).first or return account

        account.owner_name = owner["name"].to_s
        account.owner_email = owner["email_address"].to_s
        account
      end
    end
  end
end
