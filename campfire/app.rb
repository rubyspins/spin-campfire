require "spin_memo"
require "road/server"
require "road/session"
require "road/page_cache"
require "road/sqlite"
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
    READERS = SpinMemo::Cache.new(entries: 256, bytes: 4096) { App::DATA_VERSION.version }

    # Rooms a verified reader is in, for the event loop. Keyed with the session and the
    # second, as READERS is, so a dropped membership or an expired session is refused on
    # the next request: a commit changes the version and empties both.
    MEMBERSHIPS = SpinMemo::Cache.new(entries: 1024, bytes: 32 * 1024) { App::DATA_VERSION.version }

    def reader_key(signed) = "#{Time.now.to_i}:#{signed}"
    def membership_key(signed, room_id) = "#{Time.now.to_i}:#{room_id}:#{signed}"

    def verified_reader?(signed, version)
      !signed.empty? && !READERS.read(reader_key(signed), version).nil?
    end

    # True only for a reader this second's cache has already seen in this room. The loop
    # never asks the database: an unseen pair is a miss, and the route answers it.
    def verified_member?(signed, room_id, version)
      verified_reader?(signed, version) && MEMBERSHIPS.read(membership_key(signed, room_id), version) == "1"
    end

    # Called by a route that has just checked membership itself, so the loop can serve
    # that room's next request without a query.
    def remember_member(room_id)
      signed = cookie(SESSION_COOKIE).to_s
      MEMBERSHIPS.fetch(membership_key(signed, room_id)) { "1" } unless signed.empty?
      nil
    end

    def current_user_id
      return session_user_id unless request_method == "GET"

      memo(:reader) do
        signed = cookie(SESSION_COOKIE).to_s
        next 0 if signed.empty?

        reader = READERS.fetch(reader_key(signed)) do
          id = session_user_id
          id.to_s if id.positive?
        end
        reader.to_i
      end
    end

    def session_user_id
      token = session["token"].to_s
      token.empty? ? 0 : memo(token) { Store::Users.id_for_session(token) }
    end

    # The event loop skips filters and the router, so each lookup below checks access
    # itself against one database-version read and never queries: an unseen reader or
    # room is a miss, and the route answers it. They pass PAGE_VARY because the key
    # cached_page built includes those headers.

    # A page any verified reader may see: the sidebar and the search page.
    def cached_reader_page(request, response)
      signed = request.cookie(SESSION_COOKIE).to_s
      version = DATA_VERSION.version
      return false unless verified_reader?(signed, version)

      router.page_cache.serve_cached(request, response, vary: PAGE_VARY, version: version)
    end

    # A room page or its messages, for a reader a route has already found in that room.
    def cached_room_page(request, response)
      room_id = room_page_id(request.path)
      return false if room_id.zero?

      signed = request.cookie(SESSION_COOKIE).to_s
      version = DATA_VERSION.version
      return false unless verified_member?(signed, room_id, version)

      router.page_cache.serve_cached(request, response, vary: PAGE_VARY, version: version)
    end

    # The room id in /rooms/<id> or /rooms/<id>/messages, or 0 for any other path. Only
    # those two routes keep a page per room; the rest must reach the router.
    def room_page_id(path)
      rest = path.delete_prefix("/rooms/")
      return 0 if rest.equal?(path)

      slash = rest.index("/")
      unless slash.nil?
        return 0 unless rest.byteslice(slash, rest.bytesize - slash) == "/messages"

        rest = rest.byteslice(0, slash)
      end
      return 0 if rest.empty? || rest.bytesize > 18 || !rest.match?(/\A[1-9][0-9]*\z/)

      rest.to_i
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
      page.nav = Views.link_back(back)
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
    POLICY = "default-src 'self'; script-src 'self' #{UI::Assets::SCRIPT_HASHES}; style-src 'self' 'unsafe-inline'; " \
             "img-src 'self' data: blob: https:; media-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; " \
             "base-uri 'none'; form-action 'self'"

    method_override
    DATA_VERSION = Road::SQLiteVersion.new(Store.path)
    page_cache(megabytes: [ENV.fetch("CAMPFIRE_RESPONSE_CACHE_MB", "64").to_i, 0].max) { DATA_VERSION.version }
    request_ids trust_proxy: :private
    sessions secret: ENV.fetch("SECRET_KEY_BASE"), cookie: Helpers::SESSION_COOKIE, secure: ENV["DISABLE_SSL"] != "true"
    default_headers "x-content-type-options" => "nosniff", "x-frame-options" => "DENY", "referrer-policy" => "same-origin",
      "content-security-policy" => POLICY, "cache-control" => "private, no-store"

    before do
      halt 429, {error: "banned"} if UNSAFE.include?(request_method) && Store::Users.banned?(client_ip)
    end

    same_origin_writes

    before do
      next if PUBLIC.include?(path) || path.start_with?("/assets/") || path.start_with?("/join/") || path.start_with?("/session/transfers/")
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

    get("/up") { html %(<!DOCTYPE html><html><body style="background-color: green"></body></html>) }
  end
end
