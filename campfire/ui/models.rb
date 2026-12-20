# frozen_string_literal: true

require_relative "../tokens"
require_relative "../push"
require_relative "platform"
require_relative "sounds"

module Campfire
  module UI
    # What templates read. Routes build these from database rows; nothing here queries.

    # Database timestamps ("2026-01-02 03:04:05.678901", UTC) in the forms pages use.
    module Clock
      extend self

      def database(milliseconds)
        "#{Time.at(milliseconds / 1000).utc.strftime("%Y-%m-%d %H:%M:%S")}.#{(milliseconds % 1000).to_s.rjust(3, "0")}000"
      end

      def iso(text) = text.empty? ? "" : "#{text[0, 10]}T#{text[11, 8]}Z"

      def milliseconds(text)
        return 0 if text.length < 19
        seconds = Time.utc(text[0, 4].to_i, text[5, 2].to_i, text[8, 2].to_i, text[11, 2].to_i, text[14, 2].to_i, text[17, 2].to_i).to_i
        seconds * 1000 + text[20, 3].to_s.ljust(3, "0").to_i
      end
    end

    class Person
      MEMBER = 0
      ADMINISTRATOR = 1
      BOT = 2
      ACTIVE = 0
      DEACTIVATED = 1
      BANNED = 2
      TRANSFER_SECONDS = 4 * 60 * 60

      attr_reader :id, :name, :bio, :email, :role, :status, :updated_at
      # rooms: the ones a bot posts to.
      attr_accessor :avatar_attached, :bot_token, :webhook_url, :rooms, :password_tail

      def initialize(id: 0, name: "", bio: "", email: "", role: MEMBER, status: ACTIVE, updated_at: "")
        @id = id
        @name = name
        @bio = bio
        @email = email
        @role = role
        @status = status
        @updated_at = updated_at
        @avatar_attached = false
        @bot_token = ""
        @webhook_url = ""
        @rooms = []
        @password_tail = ""
        @avatar_url = ""
      end

      # From a row with the users table's column names.
      def self.from(row)
        person = new(id: row["id"].to_i, name: row["name"].to_s, bio: row["bio"].to_s, email: row["email_address"].to_s,
          role: row["role"].to_i, status: row["status"].to_i, updated_at: row["updated_at"].to_s)
        person.bot_token = row["bot_token"].to_s
        person.password_tail = Tokens.password_tail(row["password_digest"].to_s)
        person
      end

      def present? = @id > 0
      def administrator? = @role == ADMINISTRATOR
      def bot? = @role == BOT
      def active? = @status == ACTIVE
      def deactivated? = @status == DEACTIVATED
      def banned? = @status == BANNED
      def title = @bio.strip.empty? ? @name : "#{@name} – #{@bio}"
      def first_name = @name.split(" ").first.to_s
      def short_initials = @name.split(" ").first(3).map { |word| word[0, 1].to_s.capitalize }.join
      def initials = @name.scan(/\b\w/).join
      def bot_key = "#{@id}-#{@bot_token}"
      def avatar_url
        return @avatar_url unless @avatar_url.empty?
        @avatar_url = "/users/#{Tokens.avatar_token(@id)}/avatar?v=#{Clock.milliseconds(@updated_at)}"
      end
      # Bound to the password, so changing it also ends sign-in links made before.
      def transfer_token = Tokens.generate("#{@id}.#{@password_tail}", "transfer", Time.now.to_i + TRANSFER_SECONDS)
      def mention_sgid = Tokens.mention(@id)

      # Administrators manage everything. Others manage what they created.
      def can_administer?(creator_id = 0) = administrator? || (present? && creator_id == @id)
    end

    class Account
      attr_reader :name, :join_code, :custom_styles, :updated_at
      attr_accessor :logo_attached, :admins_create_rooms, :owner_name, :owner_email

      def initialize(name: "Campfire", join_code: "", custom_styles: "", updated_at: "")
        @name = name
        @join_code = join_code
        @custom_styles = custom_styles
        @updated_at = updated_at
        @logo_attached = false
        @admins_create_rooms = false
        @owner_name = ""
        @owner_email = ""
      end

      def logo_url = "/account/logo?v=#{Clock.milliseconds(@updated_at)}"
    end

    class Room
      attr_reader :id, :name, :type, :creator_id, :updated_at
      attr_accessor :users, :unread, :involvement

      def initialize(id: 0, name: "", type: "Rooms::Open", creator_id: 0, updated_at: "")
        @id = id
        @name = name
        @type = type
        @creator_id = creator_id
        @updated_at = updated_at
        @users = [Person.new].drop(1)
        @unread = false
        @involvement = "mentions"
      end

      def self.from(row)
        new(id: row["id"].to_i, name: row["name"].to_s, type: row["type"].to_s, creator_id: row["creator_id"].to_i, updated_at: row["updated_at"].to_s)
      end

      def saved? = @id > 0

      # The same room as another type, for the form that changes it.
      def as(type) = Room.new(id: @id, name: @name, type: type, creator_id: @creator_id, updated_at: @updated_at)

      def direct? = @type == "Rooms::Direct"
      def noun = direct? ? "Ping" : "room"

      def kind
        return "directs" if direct?
        @type == "Rooms::Closed" ? "closeds" : "opens"
      end

      # A direct room is named after the others in it.
      def display_name(viewer)
        return @name unless direct?
        names = others(viewer).map(&:name)
        case names.length
        when 0 then viewer.name
        when 1 then names[0]
        when 2 then "#{names[0]} and #{names[1]}"
        else "#{names[0, names.length - 1].join(", ")}, and #{names.last}"
        end
      end

      def others(viewer) = @users.reject { |user| user.id == viewer.id }

      # Who a direct room's avatar shows: the others, or the viewer when alone.
      def faces(viewer)
        people = others(viewer)
        people.empty? ? [viewer] : people
      end

      INVOLVEMENTS = %w[mentions everything nothing invisible].freeze
      DIRECT_INVOLVEMENTS = %w[everything nothing].freeze

      # What the bell changes to when pressed.
      def next_involvement
        order = direct? ? DIRECT_INVOLVEMENTS : INVOLVEMENTS
        index = order.index(@involvement)
        index.nil? ? order[0] : order[(index + 1) % order.length]
      end
    end

    class Boost
      attr_reader :id, :message_id, :content, :booster

      def initialize(id:, message_id:, content:, booster:)
        @id = id
        @message_id = message_id
        @content = content
        @booster = booster
      end
    end

    # A message's file. preview is true once its thumbnail exists.
    class Attachment
      attr_reader :id, :filename, :content_type, :width, :height, :preview

      def initialize(id:, filename:, content_type:, width: 0, height: 0, preview: false)
        @id = id
        @filename = filename
        @content_type = content_type
        @width = width
        @height = height
        @preview = preview
      end

      def video? = @content_type.start_with?("video/")
      def path = "/attachments/#{@id}"
    end

    class Message
      attr_reader :id, :client_message_id, :body, :plain_text, :created_at, :updated_at, :creator, :room
      attr_accessor :boosts, :attachment

      def initialize(id:, client_message_id:, body:, plain_text:, created_at:, updated_at:, creator:, room:)
        @id = id
        @client_message_id = client_message_id
        @body = body
        @plain_text = plain_text
        @created_at = created_at
        @updated_at = updated_at
        @creator = creator
        @room = room
        @boosts = [Boost.new(id: 0, message_id: 0, content: "", booster: creator)].drop(1)
        @attachment = nil
      end

      def path = "/rooms/#{@room.id}/messages/#{@id}"
      def permalink = "/rooms/#{@room.id}/@#{@id}"
      def sound = Sounds.for(@plain_text)
    end

    class PushSubscription
      attr_reader :id, :endpoint, :platform

      def initialize(id:, endpoint:, user_agent:)
        @id = id
        @endpoint = endpoint
        @platform = Platform.new(user_agent)
      end
    end

    # One response: who is looking, and the parts of the layout around the main content.
    class Page
      attr_reader :account, :user, :base_url, :platform
      attr_accessor :title, :body_class, :head, :nav, :sidebar, :footer, :alert, :notice, :back
      # "light" or "dark" when the person picked one, from the color_scheme cookie, else "".
      attr_accessor :color_scheme
      # Names the session without its token, so the browser can tell when it's in a new one.
      attr_accessor :session_marker

      # The VAPID public key browsers subscribe with, or "" when push is off.
      def push_key = Campfire::Push.public_key

      def initialize(account:, user:, base_url:, user_agent: "")
        @account = account
        @user = user
        @base_url = base_url
        @platform = Platform.new(user_agent)
        @title = "Campfire"
        @body_class = ""
        @head = ""
        @nav = ""
        @sidebar = ""
        @footer = ""
        @alert = ""
        @notice = ""
        @back = "/"
        @color_scheme = ""
        @session_marker = ""
      end

      # Which theme-color applies: the device's choice, unless the person picked a scheme.
      def theme_color_media(scheme)
        return "(prefers-color-scheme: #{scheme})" if @color_scheme.empty?
        @color_scheme == scheme ? "all" : "not all"
      end

      def body_classes
        names = [@body_class]
        names << "admin" if @user.administrator?
        names << "account-has-logo" if @account.logo_attached
        names.reject(&:empty?).join(" ")
      end
    end
  end
end
