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
    module Settings
      extend self

      PAGE = 500
      RECENT = 100
      SETTING = "restrict_room_creation_to_administrators"

      def account_id = Store[:accounts].get(:id).to_i
      def rename_account(name) = touch_account({name: name})
      def save_custom_styles(css) = touch_account({custom_styles: css})
      def new_join_code = touch_account({join_code: Accounts.new_join_code})
      def touch_account(changes = {}) = Store[:accounts].update(changes.merge({updated_at: Store.now}))
      def touch_user(id) = person(id).update(updated_at: Store.now)
      def person(id) = Store[:users].where(id: id)
      def avatar?(user_id) = !Files.find_attached_blob("User", user_id, "avatar").nil?
      def administrators(include_banned) = people(UI::Person::ADMINISTRATOR, include_banned, 0)
      def members(include_banned, page) = people(UI::Person::MEMBER, include_banned, (page - 1) * PAGE)
      def rooms(user_id, direct) = Rooms.all_for(user_id, direct)
      def email_taken?(email, user_id) = Store[:users].where(email_address: email).exclude(id: user_id).any?
      def email(user_id) = person(user_id).get(:email_address).to_s
      def password_digest(user_id) = person(user_id).get(:password_digest).to_s

      def restrict_room_creation(on)
        settings = Files.parse_metadata(Store[:accounts].get(:settings).to_s)
        settings[SETTING] = on
        touch_account({settings: JSON.generate(settings)})
      end

      def remove_attachment(record_type, record_id, name)
        blob_ids = Store.write do
          attached = Store[:active_storage_attachments].where(record_type: record_type, record_id: record_id, name: name)
          ids = Store.ids(attached, :blob_id)
          attached.delete
          ids
        end
        Files.purge_blobs(blob_ids)
      end

      def people(role, include_banned, offset)
        Store[:users].where(role: role, status: include_banned ? [UI::Person::ACTIVE, UI::Person::BANNED] : [UI::Person::ACTIVE])
          .order(Spinoff.function(:lower, :name), :id).limit(PAGE + 1, offset).all.map { |row| UI::Person.from(row) }
      end

      def update_profile(user_id, changes, digest, checked, ip, user_agent)
        Store.write do
          next nil if !checked.empty? && password_digest(user_id) != checked

          person(user_id).update(changes.merge({"updated_at" => Store.now}))
          next "" if digest.empty?

          person(user_id).update(password_digest: digest)
          %i[sessions push_subscriptions].each { |table| Store[table].where(user_id: user_id).delete }
          Users.start_session(user_id, ip, user_agent, digest)
        end
      end

      def last_administrator?(user_id)
        administrators = Store[:users].where(role: UI::Person::ADMINISTRATOR, status: UI::Person::ACTIVE)
        administrators.where(id: user_id).any? && administrators.exclude(id: user_id).empty?
      end

      def set_role(user_id, role)
        Store.write do
          next false if role == UI::Person::MEMBER && last_administrator?(user_id)

          person(user_id).exclude(role: UI::Person::BOT).update(role: role, updated_at: Store.now)
          true
        end
      end

      def deactivate(user_id)
        Store.write do
          next false if last_administrator?(user_id)

          Store[:memberships].where(user_id: user_id, room_id: Store[:rooms].exclude(type: Rooms::DIRECT).select(:id)).delete
          %i[push_subscriptions searches sessions].each { |table| Store[table].where(user_id: user_id).delete }
          freed = Spinoff.lit("REPLACE(email_address, '@', ?)", "-deactivated-#{SecureRandom.uuid}@")
          person(user_id).update(status: UI::Person::DEACTIVATED, email_address: freed, updated_at: Store.now)
          true
        end
      end

      def ban(user_id)
        banned = Store.write do
          next false if last_administrator?(user_id)

          sessions = Store[:sessions].where(user_id: user_id)
          ban_addresses(user_id, sessions.distinct.select_map(:ip_address))
          sessions.delete
          person(user_id).update(status: UI::Person::BANNED, updated_at: Store.now)
          true
        end
        remove_messages(user_id) if banned
        banned
      end

      def ban_addresses(user_id, addresses)
        now = Store.now
        bans = Store[:bans]
        addresses.map { |ip| ip.to_s.strip }.uniq.each do |address|
          next if address.empty? || Road.proxy_address?(address) || bans.where(user_id: user_id, ip_address: address).any?

          bans.insert(user_id: user_id, ip_address: address, created_at: now, updated_at: now)
        end
      end

      def recent_messages(user_id)
        Store[:messages].where(creator_id: user_id).reverse_order(:id).limit(RECENT).select(:id, :room_id).all
      end

      def remove_messages(user_id)
        messages = Store[:messages].where(creator_id: user_id)
        room_ids = Store.ids(messages.distinct, :room_id)
        Files.delete_messages(messages)
        Store[:rooms].where(id: room_ids).update(updated_at: Store.now)
      end

      def unban(user_id)
        Store.write do
          Store[:bans].where(user_id: user_id).delete
          person(user_id).where(status: UI::Person::BANNED).update(status: UI::Person::ACTIVE, updated_at: Store.now)
        end
      end

      def transferable(user_id, tail)
        row = person(user_id).where(status: UI::Person::ACTIVE).exclude(role: UI::Person::BOT).select(:id, :password_digest).first
        row.nil? || Tokens.password_tail(row["password_digest"].to_s) != tail ? 0 : row["id"].to_i
      end
    end
  end
end
