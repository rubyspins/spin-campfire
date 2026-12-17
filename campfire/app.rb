# frozen_string_literal: true

require "road/server"
require_relative "../vendor/road/lib/road/conditional_get"
require_relative "../vendor/road/lib/road/session"
require_relative "store/accounts"
require_relative "store/users"
require_relative "ui/helpers"
require_relative "views"

module Campfire
  # Shared request behaviour. Each area adds its routes in routes/*.rb.
  class App < Road
    UNSAFE = %w[POST PUT PATCH DELETE].freeze
    PUBLIC = ["/up", "/session/new", "/session", "/service-worker", "/service-worker.js", "/webmanifest", "/account/logo"].freeze
    POLICY = "default-src 'self'; script-src 'self' #{UI::Assets::SCRIPT_HASHES}; style-src 'self' 'unsafe-inline'; " \
             "img-src 'self' data: blob: https:; media-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; " \
             "base-uri 'none'; form-action 'self'"

    sessions secret: ENV.fetch("SECRET_KEY_BASE")
    default_headers "x-content-type-options" => "nosniff", "x-frame-options" => "DENY", "referrer-policy" => "same-origin",
      "content-security-policy" => POLICY, "cache-control" => "private, no-store"

    # Browsers say where a write comes from. A missing header is accepted: the session
    # cookie is SameSite=Lax, so another site's form does not carry it.
    before do
      site = header("sec-fetch-site").to_s
      halt 422, {error: "cross_site"} if UNSAFE.include?(request_method) && !["", "same-origin", "same-site"].include?(site)
    end

    before do
      next if PUBLIC.include?(path) || path.start_with?("/assets/")
      if current_user_id.zero?
        redirect "/session/new" if request_method == "GET" && path != "/cable"
        halt 401, {error: "unauthorized"}
      end
    end

    # The signed-in user's id, or 0. Looked up on every call, so ending a session is immediate.
    def self.current_user_id = Store::Users.id_for_session(session["token"].to_s)

    # What the layout needs about this request. Set its nav, sidebar and footer, then show it.
    def self.new_page(title)
      person = Store::Users.find(current_user_id)
      page = UI::Page.new(account: Store::Accounts.current, user: person.nil? ? UI::Person.new : person,
        base_url: base_url, user_agent: header("user-agent").to_s)
      page.title = title
      page
    end

    def self.show(page, content) = html(Views.layouts_application(page: page, content: content))

    # A piece of a page: alone for the Turbo frame that asked for it, else in the layout.
    def self.show_frame(title, content)
      return html(content) unless header("turbo-frame").to_s.empty?
      page = new_page(title)
      page.nav = Views.link_back(page.back)
      show page, content
    end

    # Lets the browser keep this answer and ask whether it changed. Call it last.
    def self.revalidate(_shown)
      set_header "cache-control", "private, no-cache"
      set_header "vary", "cookie, user-agent, turbo-frame"
      etag Tokens.signature(res.body, "etag")
      nil
    end

    # The address people reach the app at. A proxy that ends TLS sends x-forwarded-proto.
    def self.base_url
      scheme = header("x-forwarded-proto").to_s == "https" ? "https" : "http"
      "#{scheme}://#{header("host")}"
    end

    # Answers with actions made by Views.turbo_stream for the page to apply.
    def self.turbo_streams(body)
      content_type "text/vnd.turbo-stream.html; charset=utf-8"
      res.body = body
      nil
    end

    get("/up") { html %(<!DOCTYPE html><html><body style="background-color: green"></body></html>) }
  end
end
