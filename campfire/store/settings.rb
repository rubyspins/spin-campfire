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
      extend self

      MEMBER = 0
      ADMINISTRATOR = 1
      BOT = 2
      ACTIVE = 0
      DEACTIVATED = 1
      BANNED = 2
      PAGE = 500
      SETTING = "restrict_room_creation_to_administrators"

      def account_id
        Store[:accounts].get(:id).to_i
      end

      def rename_account(name) = touch_account({name: name})
      def save_custom_styles(css) = touch_account({custom_styles: css})
      def new_join_code = touch_account({join_code: Accounts.new_join_code})

      # Keeps any other settings Rails stored beside this one.
      def restrict_room_creation(on)
        settings = Files.parse_metadata(Store[:accounts].get(:settings).to_s)
        settings[SETTING] = on
        touch_account({settings: JSON.generate(settings)})
      end

      # The logo's ?v= changes with updated_at, so a new logo shows at once.
      def touch_account(changes = {}) = Store[:accounts].update(changes.merge({updated_at: Store.now}))
      def touch_user(id) = person(id).update(updated_at: Store.now)

      def person(id) = Store[:users].where(id: id)

      # Deletes an avatar or logo and its files.
      def remove_attachment(record_type, record_id, name)
        blob_ids = []
        Store.db.transaction(immediate: true) do
          attached = Store[:active_storage_attachments].where(record_type: record_type, record_id: record_id, name: name)
          blob_ids = Store.ids(attached, :blob_id)
          attached.delete
        end
        Files.purge_blobs(blob_ids) unless blob_ids.empty?
      end

      def avatar?(user_id) = !Files.find_attached_blob("User", user_id, "avatar").nil?

      # The people the account page lists: administrators, then one page of members.
      # Administrators also see who is banned, to lift it.
      def administrators(include_banned)
        people(ADMINISTRATOR, include_banned, 0)
      end

      def members(include_banned, page)
        people(MEMBER, include_banned, (page - 1) * PAGE)
      end

      def people(role, include_banned, offset)
        Store[:users].where(role: role, status: include_banned ? [ACTIVE, BANNED] : [ACTIVE])
          .order(Spinoff.function(:lower, :name), :id).limit(PAGE + 1, offset).all.map { |row| UI::Person.from(row) }
      end

      # A person's rooms for their profile, the hidden ones too, so they can show them again.
      def rooms(user_id, direct)
        type = direct ? "r.type = 'Rooms::Direct'" : "r.type != 'Rooms::Direct'"
        Rooms.load_all(Store.rows(Rooms::MEMBERSHIPS + "AND #{type} ORDER BY LOWER(COALESCE(r.name, '')), r.id", [user_id]))
      end

      def email_taken?(email, user_id)
        Store[:users].where(email_address: email).exclude(id: user_id).any?
      end

      # Only the columns given change. A new password ends every session but keep_token's, and
      # every push subscription: browsers still signed in post theirs again.
      def email(user_id) = person(user_id).get(:email_address).to_s
      def password_digest(user_id) = person(user_id).get(:password_digest).to_s

      # A new password ends every session, the changing browser's included, and every push
      # subscription. Returns that browser's new session token, "" when the password stays, or
      # nil when the password changed after checked (the digest the current password matched).
      def update_profile(user_id, changes, digest, checked, ip, user_agent)
        token = ""
        Store.db.transaction(immediate: true) do
          if !checked.empty? && password_digest(user_id) != checked
            token = nil
          else
            person(user_id).update(changes.merge({"updated_at" => Store.now}))
            unless digest.empty?
              person(user_id).update(password_digest: digest)
              Store[:sessions].where(user_id: user_id).delete
              Store[:push_subscriptions].where(user_id: user_id).delete
              token = Users.start_session(user_id, ip, user_agent, digest)
            end
          end
        end
        token
      end

      # Whether taking user_id off the administrators would leave none who can sign in.
      def last_administrator?(user_id)
        administrators = Store[:users].where(role: ADMINISTRATOR, status: ACTIVE)
        administrators.where(id: user_id).any? && administrators.exclude(id: user_id).empty?
      end

      # false when the change would leave no administrator. The checks share the write lock,
      # so two administrators demoting each other at once can't both succeed.
      def set_role(user_id, role)
        done = false
        Store.db.transaction(immediate: true) do
          unless role == MEMBER && last_administrator?(user_id)
            person(user_id).exclude(role: BOT).update(role: role, updated_at: Store.now)
            done = true
          end
        end
        done
      end

      # Leaves direct rooms and messages, frees the email address for someone new.
      def deactivate(user_id)
        done = false
        Store.db.transaction(immediate: true) do
          unless last_administrator?(user_id)
            Store[:memberships].where(user_id: user_id, room_id: Store[:rooms].exclude(type: Rooms::DIRECT).select(:id)).delete
            %i[push_subscriptions searches sessions].each { |table| Store[table].where(user_id: user_id).delete }
            freed = Spinoff.lit("REPLACE(email_address, '@', ?)", "-deactivated-#{SecureRandom.uuid}@")
            person(user_id).update(status: DEACTIVATED, email_address: freed, updated_at: Store.now)
            done = true
          end
        end
        done
      end

      # Signs the person out, blocks every public address they signed in from and removes
      # their messages. Private and loopback addresses are a proxy's or a whole office's,
      # so they are left alone. false when they are the last administrator.
      def ban(user_id)
        allowed = false
        Store.db.transaction(immediate: true) do
          unless last_administrator?(user_id)
            now = Store.now
            sessions = Store[:sessions].where(user_id: user_id)
            sessions.distinct.select_map(:ip_address).each do |ip|
              address = ip.to_s.strip
              next if address.empty? || Road.proxy_address?(address)
              next if Store[:bans].where(user_id: user_id, ip_address: address).any?
              Store[:bans].insert(user_id: user_id, ip_address: address, created_at: now, updated_at: now)
            end
            sessions.delete
            person(user_id).update(status: BANNED, updated_at: now)
            allowed = true
          end
        end
        remove_messages(user_id) if allowed
        allowed
      end

      RECENT = 100

      # The newest messages, which open pages may show and have to drop after a ban.
      def recent_messages(user_id)
        Store[:messages].where(creator_id: user_id).reverse_order(:id).limit(RECENT).select(:id, :room_id).all
      end

      # A batch per transaction, so a prolific author doesn't hold the write lock.
      def remove_messages(user_id)
        room_ids = []
        ids = message_ids(user_id)
        until ids.empty?
          blob_ids = []
          Store.db.transaction(immediate: true) do
            messages = Store[:messages].where(id: ids)
            blob_ids = Files.blob_ids_for_messages(ids)
            room_ids |= Store.ids(messages.distinct, :room_id)
            messages.delete
          end
          Files.purge_blobs(blob_ids) unless blob_ids.empty?
          ids = message_ids(user_id)
        end
        Store[:rooms].where(id: room_ids).update(updated_at: Store.now)
      end

      def message_ids(user_id)
        Store.ids(Store[:messages].where(creator_id: user_id).order(:id).limit(Rooms::BATCH))
      end

      def unban(user_id)
        Store.db.transaction(immediate: true) do
          Store[:bans].where(user_id: user_id).delete
          person(user_id).where(status: BANNED).update(status: ACTIVE, updated_at: Store.now)
        end
      end

      # Who a session transfer link signs in: someone active who isn't a bot, or 0.
      # user_id when tail still matches their password (Tokens.password_tail), else 0.
      def transferable(user_id, tail)
        row = person(user_id).where(status: ACTIVE).exclude(role: BOT).select(:id, :password_digest).first
        return 0 if row.nil? || Tokens.password_tail(row["password_digest"].to_s) != tail
        row["id"].to_i
      end
    end
  end
end
