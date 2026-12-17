# frozen_string_literal: true

require_relative "database"
require_relative "../ui/models"

module Campfire
  module Store
    module Accounts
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
