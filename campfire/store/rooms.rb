# frozen_string_literal: true

require_relative "database"
require_relative "files"
require_relative "../ui/models"

module Campfire
  module Store
    # Every read of a room goes through the reader's membership, and every membership change
    # goes through a method here that returns who gained and who lost the room.
    module Rooms
      extend self

      OPEN = "Rooms::Open"
      CLOSED = "Rooms::Closed"
      DIRECT = "Rooms::Direct"
      MEMBERSHIPS = "SELECT r.*, m.unread_at, m.involvement FROM rooms r JOIN memberships m ON m.room_id = r.id WHERE m.user_id = ? "
      DIRECTS = "SELECT r.id FROM memberships mine JOIN rooms r ON r.id = mine.room_id AND r.type = 'Rooms::Direct' WHERE mine.user_id = ?"
      # How many faces the sidebar's row of direct rooms and suggestions shows.
      FACES = 20
      # Messages deleted per transaction, so other writers get turns.
      BATCH = 500

      # User ids. A room change that touches nobody has both empty.
      Change = Struct.new(:room_id, :gained, :lost)

      # nil when the user isn't in the room.
      def find_for(user_id, room_id)
        load_all(Store.rows(MEMBERSHIPS + "AND r.id = ?", [user_id, room_id])).first
      end

      def member?(user_id, room_id)
        Store[:memberships].where(user_id: user_id, room_id: room_id).any?
      end

      # Whether a session's person is still in the room. Sockets ask before every delivery.
      def reaches?(token, room_id) = !involvement(token, room_id).empty?

      # The same, for a room they keep in their sidebar.
      def listed?(token, room_id) = !["", "invisible"].include?(involvement(token, room_id))

      # "" when the session ended or the person isn't in the room.
      def involvement(token, room_id)
        row = Store.row("SELECT COALESCE(m.involvement, 'mentions') AS involvement FROM sessions s JOIN users u ON u.id = s.user_id AND u.status = 0 " \
                        "JOIN memberships m ON m.user_id = u.id WHERE s.token = ? AND m.room_id = ?", [token, room_id])
        row.nil? ? "" : row["involvement"].to_s
      end

      # The room to open: the last one visited while the user is still in it, else their
      # first. 0 when they are in none.
      def landing_id(user_id, last_id)
        return last_id if last_id > 0 && member?(user_id, last_id)
        first_id("SELECT r.id FROM memberships m JOIN rooms r ON r.id = m.room_id WHERE m.user_id = ? ORDER BY r.created_at, r.id LIMIT 1", [user_id])
      end

      # The first room ever made, which shows the welcome message. 0 when there is none.
      def original_id = first_id("SELECT id FROM rooms ORDER BY created_at, id LIMIT 1", [])

      # The id in the first row, or 0. Rooms go by creation time, as Rails orders them.
      def first_id(sql, binds)
        row = Store.rows(sql, binds).first
        row.nil? ? 0 : row["id"].to_i
      end

      # The shared rooms in a user's sidebar, by name.
      def shared(user_id)
        load_all(Store.rows(MEMBERSHIPS + "AND r.type != 'Rooms::Direct' AND m.involvement != 'invisible' ORDER BY LOWER(r.name), r.id", [user_id]))
      end

      # The direct rooms in a user's sidebar, last used first.
      def directs(user_id)
        load_all(Store.rows(MEMBERSHIPS + "AND r.type = 'Rooms::Direct' AND m.involvement != 'invisible' ORDER BY r.updated_at DESC, r.id DESC", [user_id]))
      end

      # People the user has no direct room with yet, filling what their direct rooms leave free.
      def suggestions(user_id)
        taken = Store.row("SELECT COUNT(DISTINCT user_id) AS total FROM memberships WHERE room_id IN (#{DIRECTS})", [user_id])["total"].to_i
        limit = FACES - taken - 1
        return [] if limit <= 0
        Store.rows("SELECT * FROM users WHERE status = 0 AND id != ? AND id NOT IN " \
                   "(SELECT user_id FROM memberships WHERE room_id IN (#{DIRECTS})) ORDER BY created_at, id LIMIT ?",
          [user_id, user_id, limit]).map { |row| UI::Person.from(row) }
      end

      # The people in these rooms, by room id, in user id order as Rails lists them.
      def users_by_room(room_ids)
        users = {}
        return users if room_ids.empty?
        Store.rows("SELECT m.room_id, u.* FROM users u JOIN memberships m ON m.user_id = u.id WHERE m.room_id IN (#{Store::IDS}) ORDER BY m.room_id, m.user_id", [Store.id_list(room_ids)]).each do |row|
          (users[row["room_id"].to_i] ||= []) << UI::Person.from(row)
        end
        users
      end

      def member_ids(room_id)
        Store.ids(Store[:memberships].where(room_id: room_id).order(:user_id), :user_id)
      end

      def load_all(rows)
        rooms = rows.map do |row|
          room = UI::Room.from(row)
          room.unread = !row["unread_at"].nil?
          room.involvement = row["involvement"].to_s
          room
        end
        users = users_by_room(rooms.select(&:direct?).map(&:id))
        rooms.each { |room| room.users = users.fetch(room.id) if users.key?(room.id) }
        rooms
      end

      # Everyone joins an open room. A closed one has its creator and user_ids.
      def create(type, name, creator_id, user_ids)
        change = Change.new(0, [], [])
        Store.db.transaction(immediate: true) do
          change = add(type, name, creator_id, type == OPEN ? active_ids : active_ids & (user_ids + [creator_id]))
        end
        change
      end

      # The direct room with exactly these people and the creator, made if there is none.
      def start_direct(creator_id, user_ids)
        change = Change.new(0, [], [])
        Store.db.transaction(immediate: true) do
          ids = active_ids & (user_ids + [creator_id])
          existing = direct_id(ids)
          change = existing > 0 ? Change.new(existing, [], []) : add(DIRECT, "", creator_id, ids)
        end
        change
      end

      # Renames a shared room and sets who is in it: everyone when open, else user_ids.
      # Someone has to stay, so an empty list keeps the person asking.
      def update(room_id, type, name, actor_id, user_ids)
        change = Change.new(room_id, [], [])
        Store.db.transaction(immediate: true) do
          Store[:rooms].where(id: room_id).update(type: type, name: name, updated_at: Store.now)
          wanted = type == OPEN ? active_ids : active_ids & user_ids
          wanted = [actor_id] if wanted.empty?
          current = member_ids(room_id)
          change.gained = wanted - current
          change.lost = current - wanted
          revoke(room_id, change.lost)
          grant(room_id, change.gained, "mentions")
        end
        change
      end

      # Others lose the room at once. The person deleting keeps it until the messages are
      # gone, so an interrupted deletion can be repeated.
      def delete(room_id, actor_id)
        lost = []
        Store.db.transaction(immediate: true) do
          lost = member_ids(room_id)
          revoke(room_id, lost - [actor_id])
        end
        messages = Store[:messages]
        loop do
          ids = []
          blob_ids = []
          Store.db.transaction(immediate: true) do
            ids = Store.ids(messages.where(room_id: room_id).limit(BATCH))
            next if ids.empty?
            blob_ids = Files.blob_ids_for_messages(ids)
            messages.where(id: ids).delete
          end
          break if ids.empty?
          Files.purge_blobs(blob_ids) unless blob_ids.empty?
        end
        Store[:rooms].where(id: room_id).delete
        Change.new(room_id, [], lost)
      end

      # For a new person. Returns the ids of the rooms they joined.
      def join_open(user_id)
        ids = Store.ids(Store[:rooms].where(type: OPEN).exclude(id: Store[:memberships].where(user_id: user_id).select(:room_id)).order(:id))
        ids.each { |id| grant(id, [user_id], "mentions") }
        ids
      end

      def set_involvement(user_id, room_id, value)
        Store[:memberships].where(user_id: user_id, room_id: room_id).update(involvement: value, updated_at: Store.now)
      end

      def active_ids = Store.ids(Store[:users].where(status: 0).order(:id))

      def direct_id(user_ids)
        row = Store.row("SELECT r.id FROM rooms r JOIN memberships m ON m.room_id = r.id WHERE r.type = 'Rooms::Direct' GROUP BY r.id " \
                        "HAVING COUNT(*) = ? AND SUM(m.user_id IN (#{Store::IDS})) = ? ORDER BY r.id LIMIT 1", [user_ids.length, Store.id_list(user_ids), user_ids.length])
        row.nil? ? 0 : row["id"].to_i
      end

      def add(type, name, creator_id, user_ids)
        now = Store.now
        id = Store[:rooms].insert(name: type == DIRECT ? nil : name, type: type, creator_id: creator_id, created_at: now, updated_at: now)
        grant(id, user_ids, type == DIRECT ? "everything" : "mentions")
        Change.new(id, user_ids, [])
      end

      def grant(room_id, user_ids, involvement)
        return if user_ids.empty?
        now = Store.now
        rows = user_ids.map { |id| [room_id, id, involvement, now, now] }
        Store[:memberships].import(%i[room_id user_id involvement created_at updated_at], rows)
      end

      def revoke(room_id, user_ids)
        Store[:memberships].where(room_id: room_id, user_id: user_ids).delete unless user_ids.empty?
      end
    end
  end
end
