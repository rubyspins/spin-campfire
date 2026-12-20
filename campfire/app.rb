require "spin_memo"
require "road/server"
require "road/session"
require "road/page_cache"
require "road/sqlite"
require_relative "addresses"
require_relative "push"
require_relative "store/accounts"
require_relative "store/users"
require_relative "ui/helpers"
require_relative "views"

module Campfire
  # What a cached page also depends on, besides its address and cookies: the layout reads
  # the user agent, and a Turbo frame gets the page without it.
  PAGE_VARY = %w[user-agent turbo-frame].freeze

  module Helpers
    # A path on this site, short enough for the session cookie. "//host" and "/\\host" are
    # other sites to a browser, which also drops tabs and newlines.
    def local_path?(value)
      value.bytesize <= 1000 && value.valid_encoding? && value.start_with?("/") && !value.start_with?("//") && !value.include?("\\") && !value.match?(/[\x00-\x1f\x7f]/)
    end

    def client_ip = Addresses.client(req.remote_addr.to_s, ip.to_s)

    SESSION_COOKIE = "session_token"
    # A read can reuse a verified cookie until the next commit, including a logout
    # from another worker. Recheck each second for the hourly last_active_at update.
    READERS = SpinMemo::Cache.new(entries: 256, bytes: 4096) { App::DATA_VERSION.version }

    def reader_key(signed) = "#{Time.now.to_i}:#{signed}"

    def verified_reader?(request)
      signed = request.cookies[SESSION_COOKIE].to_s
      return false if signed.empty? || READERS.size.zero?

      !READERS.fetch(reader_key(signed)) { next nil }.nil?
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

    # On writes the token can change halfway through signing in or changing a password.
    def session_user_id
      token = session["token"].to_s
      token.empty? ? 0 : memo(token) { Store::Users.id_for_session(token) }
    end

    # What the layout needs about this request. Set its nav, sidebar and footer, then show it.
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

    def show(page, content)
      alert = session.delete("alert").to_s
      page.alert = alert if page.alert.empty?
      html(Views.layouts_application(page: page, content: content))
    end

    # A piece of a page: alone for the Turbo frame that asked for it, else in the layout.
    # A frame opened on its own gets the bare layout, as in Rails.
    def show_frame(content)
      return html(content) unless header("turbo-frame").to_s.empty?

      show new_page("Campfire"), content
    end

    # Rails answers a browser that opens a stream or manifest address itself with 406.
    def refuse_page_visit
      halt 406, "" if header("accept").to_s.start_with?("text/html")
    end

    # For a page the browser may keep and ask about again (cached_page's etag: true).
    def revalidated
      set_header "cache-control", "private, no-cache"
      set_header "vary", "cookie"
      nil
    end

    # The address people reach the app at. A proxy that ends TLS sends x-forwarded-proto.
    def base_url
      scheme = header("x-forwarded-proto").to_s == "https" ? "https" : "http"
      "#{scheme}://#{header("host")}"
    end

    # Answers with actions made by Views.turbo_stream for the page to apply.
    def turbo_streams(body)
      content_type "text/vnd.turbo-stream.html; charset=utf-8"
      res.body = body
      nil
    end
  end

  # Shared request behaviour. Each area adds its routes in routes/*.rb.
  class App < Road
    extend Helpers

    UNSAFE = %w[POST PUT PATCH DELETE].freeze
    PUBLIC = ["/up", "/first_run", "/session/new", "/session", "/service-worker", "/service-worker.js", "/webmanifest", "/account/logo"].freeze
    # The bot API: a key in the path or a bearer token, and no session. routes/bots.rb checks it.
    BOT_API = %r{\A/rooms/\d+/(?:bot|\d+-[A-Za-z0-9]*)/messages(?:/\d+(?:/boosts(?:/\d+)?)?)?\z}
    POLICY = "default-src 'self'; script-src 'self' #{UI::Assets::SCRIPT_HASHES}; style-src 'self' 'unsafe-inline'; " \
             "img-src 'self' data: blob: https:; media-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; " \
             "base-uri 'none'; form-action 'self'"

    method_override
    # Rendered pages, kept by each worker and dropped at any commit to the database
    # (road/page_cache). CAMPFIRE_RESPONSE_CACHE_MB, as in Rails Campfire; 0 turns it off.
    DATA_VERSION = Road::SQLiteVersion.new(Store.path)
    page_cache(megabytes: [ENV.fetch("CAMPFIRE_RESPONSE_CACHE_MB", "64").to_i, 0].max) { DATA_VERSION.version }
    # Makes the server hand each request its socket's peer, for client_ip.
    request_ids trust_proxy: :private
    # Named like the Rails app's cookie, which clients of it look for after signing in.
    sessions secret: ENV.fetch("SECRET_KEY_BASE"), cookie: Helpers::SESSION_COOKIE, secure: ENV["DISABLE_SSL"] != "true"
    default_headers "x-content-type-options" => "nosniff", "x-frame-options" => "DENY", "referrer-policy" => "same-origin",
      "content-security-policy" => POLICY, "cache-control" => "private, no-store"

    before do
      halt 429, {error: "banned"} if UNSAFE.include?(request_method) && Store::Users.banned?(client_ip)
    end

    # Browsers say where a write comes from in Sec-Fetch-Site, and older ones in Origin. A
    # request with neither is accepted: the session cookie is SameSite=Lax, so another
    # site's form does not carry it.
    before do
      next unless UNSAFE.include?(request_method)

      site = header("sec-fetch-site").to_s
      origin = header("origin").to_s
      allowed = site.empty? ? (origin.empty? || origin == base_url) : %w[same-origin same-site].include?(site)
      halt 422, {error: "cross_site"} unless allowed
    end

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
