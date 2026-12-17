# frozen_string_literal: true

require "road/server"
require_relative "../vendor/road/lib/road/session"
require_relative "store/users"
require_relative "views"

module Campfire
  # Shared request behaviour. Each area adds its routes in routes/*.rb.
  class App < Road
    UNSAFE = %w[POST PUT PATCH DELETE].freeze
    PUBLIC = ["/up", "/session/new", "/session"].freeze

    sessions secret: ENV.fetch("SECRET_KEY_BASE")
    default_headers "x-content-type-options" => "nosniff", "x-frame-options" => "SAMEORIGIN"

    # Browsers say where a write comes from. A missing header is accepted: the session
    # cookie is SameSite=Lax, so another site's form does not carry it.
    before do
      site = header("sec-fetch-site").to_s
      halt 422, {error: "cross_site"} if UNSAFE.include?(request_method) && !["", "same-origin", "same-site"].include?(site)
    end

    before do
      next if PUBLIC.include?(path)
      if current_user_id.zero?
        redirect "/session/new" if request_method == "GET" && path != "/cable"
        halt 401, {error: "unauthorized"}
      end
    end

    # The signed-in user's id, or 0. Looked up on every call, so ending a session is immediate.
    def self.current_user_id = Store::Users.id_for_session(session["token"].to_s)

    # Renders body inside the layout. Build body first: natively, a bare call such as form or
    # current_user_id fails with NameError in a block nested inside a route's block.
    def self.page(title, body) = html(Views.layouts_application(title: title) { body })

    get("/up") { html %(<!DOCTYPE html><html><body style="background-color: green"></body></html>) }
  end
end
