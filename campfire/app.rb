# frozen_string_literal: true

require "road/server"
require "road/session"
require_relative "../vendor/road/lib/road/conditional_get"
require_relative "store/accounts"
require_relative "store/users"
require_relative "ui/helpers"
require_relative "views"

module Campfire
  module Helpers
    # A path on this site, short enough for the session cookie. "//host" and "/\\host" are
    # other sites to a browser, which also drops tabs and newlines.
    def local_path?(value)
      value.bytesize <= 1000 && value.valid_encoding? && value.start_with?("/") && !value.start_with?("//") && !value.include?("\\") && !value.match?(/[\x00-\x1f\x7f]/)
    end

    # The signed-in user's id, or 0. Looked up on every call, so ending a session is immediate.
    def current_user_id = Store::Users.id_for_session(session["token"].to_s)

    # What the layout needs about this request. Set its nav, sidebar and footer, then show it.
    def new_page(title)
      person = Store::Users.find(current_user_id)
      page = UI::Page.new(account: Store::Accounts.current, user: person.nil? ? UI::Person.new : person,
        base_url: base_url, user_agent: header("user-agent").to_s)
      page.title = title
      page
    end

    def show(page, content) = html(Views.layouts_application(page: page, content: content))

    # A piece of a page: alone for the Turbo frame that asked for it, else in the layout.
    def show_frame(title, content)
      return html(content) unless header("turbo-frame").to_s.empty?
      page = new_page(title)
      page.nav = Views.link_back(page.back)
      show page, content
    end

    # Lets the browser keep this answer and ask whether it changed. Call it last.
    def revalidate(_shown)
      set_header "cache-control", "private, no-cache"
      set_header "vary", "cookie, user-agent, turbo-frame"
      etag Tokens.signature(res.body, "etag")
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
    # Named like the Rails app's cookie, which clients of it look for after signing in.
    sessions secret: ENV.fetch("SECRET_KEY_BASE"), cookie: "session_token", secure: ENV["DISABLE_SSL"] != "true"
    default_headers "x-content-type-options" => "nosniff", "x-frame-options" => "DENY", "referrer-policy" => "same-origin",
      "content-security-policy" => POLICY, "cache-control" => "private, no-store"

    before do
      halt 429, {error: "banned"} if UNSAFE.include?(request_method) && Store::Users.banned?(ip.to_s)
    end

    # Browsers say where a write comes from in Sec-Fetch-Site, and older ones in Origin. A
    # request with neither is accepted: the session cookie is SameSite=Lax, so another
    # site's form does not carry it.
    before do
      next unless UNSAFE.include?(request_method)
      site = header("sec-fetch-site").to_s
      origin = header("origin").to_s
      allowed = site.empty? ? (origin.empty? || origin == base_url) : ["same-origin", "same-site"].include?(site)
      halt 422, {error: "cross_site"} unless allowed
    end

    before do
      next if PUBLIC.include?(path) || path.start_with?("/assets/") || path.start_with?("/join/") || path.start_with?("/session/transfers/")
      next if path.match?(BOT_API)
      if current_user_id.zero?
        if request_method == "GET" && path != "/cable"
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
