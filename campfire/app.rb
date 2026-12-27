require "spin_memo"
require "road/server"
require "road/session"
require "road/page_cache"
require_relative "push"
require_relative "store/accounts"
require_relative "store/users"
require_relative "ui/helpers"
require_relative "views"

module Campfire
  PAGE_VARY = %w[user-agent turbo-frame].freeze

  module Helpers
    SESSION_COOKIE = "session_token"
    # Reuse a verified GET cookie until the next commit; recheck every second for hourly last_active_at.
    READERS = SpinMemo::Cache.new(entries: 256, bytes: 4096) { Store::ReadCache.version }

    def reader_key(signed) = "#{Time.now.to_i}:#{signed}"

    # The database's version when this request first asked. Its checks and its page all go by
    # that one, so a page that is kept costs one look at the database.
    def seen_version = memo(:seen_version) { Store::ReadCache.version }

    def current_user_id
      return session_user_id unless request_method == "GET"

      memo(:reader) do
        signed = cookie(SESSION_COOKIE).to_s
        next 0 if signed.empty?

        key = reader_key(signed)
        reader = READERS.read(key, seen_version) || READERS.fetch(key) do
          id = session_user_id
          id.to_s if id.positive?
        end
        reader.to_i
      end
    end

    def member?(room_id)
      user_id = current_user_id
      Store::ReadCache.fetch("m:#{user_id}:#{room_id}", seen_version) { Store::Rooms.member?(user_id, room_id) }
    end

    def session_user_id
      token = session["token"].to_s
      token.empty? ? 0 : memo(token) { Store::Users.id_for_session(token) }
    end

    def new_page(title)
      person = Store::Users.find(current_user_id)
      page = UI::Page.new(account: Store::Accounts.current, user: person.nil? ? UI::Person.new : person,
        base_url: base_url, user_agent: header("user-agent").to_s)
      page.title = title
      page.push_key = Push.public_key
      scheme = cookies["color_scheme"].to_s
      page.color_scheme = scheme if scheme == "light" || scheme == "dark"
      token = session["token"].to_s
      page.session_marker = OpenSSL::Digest::SHA256.hexdigest("push-subscription-session-#{token}") unless token.empty?
      page
    end

    def back_page(title, back)
      page = new_page(title)
      page.back = back
      page.nav = Views.link_back(path: back)
      page
    end

    def show(page, content)
      alert = session.delete("alert").to_s
      page.alert = alert if page.alert.empty?
      html Views.layouts_application(page: page, content: content)
    end

    def show_frame(content)
      return html content unless header("turbo-frame").to_s.empty?

      show new_page("Campfire"), content
    end

    def refuse_page_visit
      halt 406, "" if header("accept").to_s.start_with?("text/html")
    end

    def revalidated
      set_header "cache-control", "private, no-cache"
      set_header "vary", "cookie"
      nil
    end

    def turbo_streams(body)
      content_type "text/vnd.turbo-stream.html; charset=utf-8"
      res.body = body
      nil
    end
  end

  class App < Road
    extend Helpers

    UNSAFE = %w[POST PUT PATCH DELETE].freeze
    PUBLIC = ["/up", "/first_run", "/session/new", "/session", "/service-worker", "/service-worker.js", "/webmanifest", "/account/logo"].freeze
    BOT_API = %r{\A/rooms/\d+/(?:bot|\d+-[A-Za-z0-9]*)/messages(?:/\d+(?:/boosts(?:/\d+)?)?)?\z}

    method_override
    page_cache(megabytes: [ENV.fetch("CAMPFIRE_RESPONSE_CACHE_MB", "64").to_i, 0].max) { Store::ReadCache.version }
    request_ids trust_proxy: :private
    sessions secret: ENV.fetch("SECRET_KEY_BASE"), cookie: Helpers::SESSION_COOKIE, secure: ENV["DISABLE_SSL"] != "true"
    default_headers "x-content-type-options" => "nosniff", "x-frame-options" => "DENY", "referrer-policy" => "same-origin",
      "cache-control" => "private, no-store"
    content_security_policy default_src: :self, script_src: [:self, UI::Assets::SCRIPT_HASHES], style_src: %i[self unsafe_inline],
      img_src: [:self, "data:", "blob:", "https:"], media_src: [:self, "blob:"], connect_src: :self,
      frame_ancestors: :none, base_uri: :none, form_action: :self

    before do
      halt 429, {error: "banned"} if UNSAFE.include?(request_method) && Store::Users.banned?(client_ip)
    end

    same_origin_writes

    before do
      next if PUBLIC.include?(path) || path.start_with?("/assets/") || path.start_with?("/join/") || path.start_with?("/session/transfers/")
      next if path.start_with?("/session/password_resets")
      next if path.start_with?("/rooms/") && path.match?(BOT_API)

      if current_user_id.zero?
        if request_method == "GET" && path != "/cable"
          not_found! unless router.path_matched?(path) # Rails answers an unknown address before asking who you are
          redirect "/first_run" unless Store::Accounts.exists?

          asked = req.query_string.to_s.empty? ? path : "#{path}?#{req.query_string}"
          session["return_to"] = asked if local_path?(asked)
          redirect "/session/new"
        end
        halt 401, {error: "unauthorized"}
      end
    end

    get("/up", on: :loop) { html %(<!DOCTYPE html><html><body style="background-color: green"></body></html>) }
  end
end
