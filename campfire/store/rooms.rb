require_relative "database"
require_relative "files"
require_relative "read_cache"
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
      FACES = 20

      Change = Struct.new(:room_id, :gained, :lost)

      MINE = Spinoff.from(:rooms).join(:memberships, room_id: :id).where(memberships: {user_id: ARG})
        .select(rooms: :*, memberships: %i[unread_at involvement])
      MY_ROOM = MINE.where(rooms: {id: ARG}).query
      MEMBER = Spinoff.from(:memberships).where(room_id: ARG, user_id: ARG).query
      INVOLVEMENT = Spinoff.from(:sessions).join(:users, id: :user_id).join(:memberships, user_id: :id)
        .where(sessions: {token: ARG}, users: {status: 0}, memberships: {room_id: ARG}).select(memberships: :involvement).query
      FIRST = Spinoff.from(:rooms).join(:memberships, room_id: :id).where(memberships: {user_id: ARG})
        .order(rooms: %i[created_at id]).select(rooms: :id).query
      BY_NAME = [Spinoff.lit("LOWER(COALESCE(rooms.name, ''))"), {rooms: :id}].freeze
      LISTED = MINE.exclude(memberships: {involvement: "invisible"})
      SHARED = LISTED.exclude(rooms: {type: DIRECT}).order(*BY_NAME).query
      DIRECTS = LISTED.where(rooms: {type: DIRECT}).reverse_order(rooms: %i[updated_at id]).query
      ACQUAINTED = Spinoff.from(:memberships).select(:user_id).distinct.where(
        room_id: Spinoff.from(:rooms).join(:memberships, room_id: :id).where(memberships: {user_id: ARG}, rooms: {type: DIRECT}).select(rooms: :id)
      )
      ACQUAINTANCES = ACQUAINTED.query
      STRANGERS = Spinoff.from(:users).where(status: 0).exclude(id: ARG).exclude(id: ACQUAINTED).order(:created_at, :id).limit(FACES).query
      PEOPLE = Spinoff.from(:users).join(:memberships, user_id: :id).where(Store.among("memberships.room_id"))
        .order(memberships: %i[room_id user_id]).select(memberships: :room_id, users: :*).query
      DIRECT_OF = Spinoff.from(:rooms).join(:memberships, room_id: :id).where(rooms: {type: DIRECT}).group(rooms: :id)
        .having("COUNT(*) = ?", ARG).having("SUM(memberships.user_id IN (SELECT value FROM json_each(?))) = ?", ARG, ARG)
        .order(rooms: :id).select(rooms: :id).query

      def find_for(user_id, room_id) = ReadCache.fetch("rf:#{user_id}:#{room_id}") { load_all(MY_ROOM.all(Store.db, user_id, room_id)).first }
      def member?(user_id, room_id) = MEMBER.any?(Store.db, room_id, user_id)
      def reaches?(token, room_id) = !involvement(token, room_id).empty?
      def listed?(token, room_id) = !["", "invisible"].include?(involvement(token, room_id))
      def landing_id(user_id, last_id) = last_id > 0 && member?(user_id, last_id) ? last_id : FIRST.get(Store.db, user_id).to_i
      def original_id = ReadCache.fetch("orig") { Store[:rooms].order(:created_at, :id).get(:id).to_i }
      def shared(user_id) = ReadCache.fetch("rs:#{user_id}") { load_all(SHARED.all(Store.db, user_id)) }
      def directs(user_id) = ReadCache.fetch("rd:#{user_id}") { load_all(DIRECTS.all(Store.db, user_id)) }
      def member_ids(room_id) = Store.ids(Store[:memberships].where(room_id: room_id).order(:user_id), :user_id)
      def active_ids = Store.ids(Store[:users].where(status: 0).order(:id))
      def direct_id(user_ids) = DIRECT_OF.get(Store.db, user_ids.length, Store.id_list(user_ids), user_ids.length).to_i

      def involvement(token, room_id)
        row = INVOLVEMENT.first(Store.db, token, room_id)
        row.nil? ? "" : (row["involvement"] || "mentions").to_s
      end

      def all_for(user_id, direct)
        rooms = direct ? MINE.where(rooms: {type: DIRECT}) : MINE.exclude(rooms: {type: DIRECT})
        load_all(rooms.order(*BY_NAME).query.all(Store.db, user_id))
      end

      def suggestions(user_id)
        ReadCache.fetch("rg:#{user_id}") do
          free = FACES - ACQUAINTANCES.count(Store.db, user_id) - 1
          free <= 0 ? [] : STRANGERS.all(Store.db, user_id, user_id).first(free).map { |row| person_from(row) }
        end
      end

      def users_by_room(room_ids)
        users = {}
        PEOPLE.each(Store.db, Store.id_list(room_ids)) { |row| (users[row["room_id"].to_i] ||= []) << person_from(row) } unless room_ids.empty?
        users
      end

      def person_from(row)
        person = UI::Person.from(row)
        person.avatar_url
        person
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

      def create(type, name, creator_id, user_ids)
        Store.write { add(type, name, creator_id, type == OPEN ? active_ids : active_ids & (user_ids + [creator_id])) }
      end

      def start_direct(creator_id, user_ids)
        Store.write do
          ids = active_ids & (user_ids + [creator_id])
          existing = direct_id(ids)
          existing > 0 ? Change.new(existing, [], []) : add(DIRECT, "", creator_id, ids)
        end
      end

      def update(room_id, type, name, actor_id, user_ids)
        Store.write do
          Store[:rooms].where(id: room_id).update(type: type, name: name, updated_at: Store.now)
          wanted = type == OPEN ? active_ids : active_ids & user_ids
          wanted = [actor_id] if wanted.empty?
          current = member_ids(room_id)
          change = Change.new(room_id, wanted - current, current - wanted)
          revoke(room_id, change.lost)
          grant(room_id, change.gained, "mentions")
          change
        end
      end

      def delete(room_id, actor_id)
        lost = Store.write do
          members = member_ids(room_id)
          revoke(room_id, members - [actor_id])
          members
        end
        Files.delete_messages(Store[:messages].where(room_id: room_id))
        Store[:rooms].where(id: room_id).delete
        Change.new(room_id, [], lost)
      end

      def join_open(user_id)
        ids = Store.ids(Store[:rooms].where(type: OPEN).exclude(id: Store[:memberships].where(user_id: user_id).select(:room_id)).order(:id))
        ids.each { |id| grant(id, [user_id], "mentions") }
        ids
      end

      def set_involvement(user_id, room_id, value)
        Store[:memberships].where(user_id: user_id, room_id: room_id).update(involvement: value, updated_at: Store.now)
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
        Store[:memberships].import(%i[room_id user_id involvement created_at updated_at], user_ids.map { |id| [room_id, id, involvement, now, now] })
      end

      def revoke(room_id, user_ids)
        Store[:memberships].where(room_id: room_id, user_id: user_ids).delete unless user_ids.empty?
      end
    end
  end
end
