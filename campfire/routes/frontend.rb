# frozen_string_literal: true

require "json"
require_relative "../app"

module Campfire
  class App < Road
    # Where the files in public/ are. Relative to the working directory by default.
    PUBLIC_DIR = ENV.fetch("PUBLIC_DIR", "public")
    FOREVER = "public, max-age=31536000, immutable"
    TYPES = {"mp3" => "audio/mpeg"}.freeze

    def self.public_file(name, type, cache)
      not_found! unless Road.safe_path?(name)
      path = "#{PUBLIC_DIR}/#{name}"
      not_found! unless File.file?(path)
      set_header "cache-control", cache
      res.send_path(type, path)
      nil
    end

    def self.type_of(name)
      extension = name.split(".").last.to_s
      TYPES.fetch(extension) { Road::MIME_TYPES.fetch(extension, "application/octet-stream") }
    end

    get("/assets/*file") { |file| public_file("assets/#{file}", type_of(file), FOREVER) }
    get("/service-worker") { public_file("service-worker.js", "text/javascript; charset=utf-8", "no-cache") }
    get("/service-worker.js") { public_file("service-worker.js", "text/javascript; charset=utf-8", "no-cache") }

    # Generated pictures until uploads.md adds the uploaded ones.
    get("/account/logo") do
      name = query["size"].to_s == "small" ? "logos/app-icon-192.png" : "logos/app-icon.png"
      public_file(Views.asset(name).delete_prefix("/"), "image/png", "public, max-age=300, stale-while-revalidate=604800")
    end

    get "/users/:token/avatar" do |token|
      person = Store::Users.find(Tokens.verify(token, "avatar").to_i)
      not_found! if person.nil?
      set_header "cache-control", "public, max-age=1800, stale-while-revalidate=604800"
      content_type "image/svg+xml"
      if person.bot?
        public_file(Views.asset("default-bot-avatar.svg").delete_prefix("/"), "image/svg+xml", "public, max-age=1800")
      else
        res.body = Views.initials_svg(person)
        nil
      end
    end

    get "/webmanifest" do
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
