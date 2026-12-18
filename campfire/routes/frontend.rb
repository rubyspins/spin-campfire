# frozen_string_literal: true

require "json"
require_relative "../app"

module Campfire
  module FrontendHelpers
    # Where the files in public/ are. Relative to the working directory by default.
    PUBLIC_DIR = ENV.fetch("PUBLIC_DIR", "public")
    TYPES = {"mp3" => "audio/mpeg"}.freeze

    def public_file(name, type, cache)
      not_found! unless Road.safe_path?(name)
      path = "#{PUBLIC_DIR}/#{name}"
      not_found! unless File.file?(path)
      set_header "cache-control", cache
      res.send_path(type, path)
      nil
    end

    # Rails' error pages, for a person who opens a missing page or hits a fault. Fetches,
    # frames and API clients keep the short answer.
    def error_page(code)
      path = "#{PUBLIC_DIR}/#{code}.html"
      return false unless request_method == "GET" && header("turbo-frame").to_s.empty? && header("accept").to_s.include?("text/html") && File.file?(path)
      res.send_path("text/html; charset=utf-8", path)
      true
    end

    def type_of(name)
      extension = name.split(".").last.to_s
      TYPES.fetch(extension) { Road::MIME_TYPES.fetch(extension, "application/octet-stream") }
    end
  end

  class App < Road
    extend FrontendHelpers

    FOREVER = "public, max-age=31536000, immutable"

    not_found { error_page(404) }
    error { |_error| text("Internal Server Error") unless error_page(500) }

    get("/assets/*file") { |file| public_file("assets/#{file}", type_of(file), FOREVER) }
    get("/service-worker") { public_file("service-worker.js", "text/javascript; charset=utf-8", "no-cache") }
    get("/service-worker.js") { public_file("service-worker.js", "text/javascript; charset=utf-8", "no-cache") }

    get "/webmanifest" do
      refuse_page_visit
      account = Store::Accounts.current
      logo = account.logo_url
      content_type "application/manifest+json"
      res.body = JSON.generate({
        "name" => account.name, "short_name" => "Campfire", "start_url" => "/", "scope" => "/", "display" => "standalone",
        "description" => "A chat app from the makers of Basecamp and HEY.", "categories" => %w[social business productivity],
        "theme_color" => "#ffffff", "background_color" => "#ffffff",
        "icons" => [{"src" => "#{logo}&size=small", "type" => "image/png", "sizes" => "192x192"},
          {"src" => logo, "type" => "image/png", "sizes" => "512x512"},
          {"src" => logo, "type" => "image/png", "sizes" => "512x512", "purpose" => "maskable"}],
        "shortcuts" => [{"name" => "New chat room", "description" => "Open Campfire and start a new chat room", "url" => "/rooms/opens/new"},
          {"name" => "My profile", "description" => "Open Campfire and view your profile", "url" => "/users/me/profile"}],
        "screenshots" => %w[android-chat android-sidebar android-dark-mode].map { |name|
          {"src" => Views.asset("screenshots/#{name}.png"), "sizes" => "1080x2400", "form_factor" => "narrow"}
        }
      })
      nil
    end
  end
end
