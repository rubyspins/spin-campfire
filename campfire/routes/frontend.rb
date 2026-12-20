require "json"
require_relative "../app"

module Campfire
  # Immutable fingerprinted files under /assets/, kept in memory once read.
  class AssetCache
    MAX_ENTRIES = 128
    MAX_BYTES = 262_144
    COMPRESSIBLE = %w[text/css text/javascript image/svg+xml application/json].freeze
    Entry = Struct.new(:type, :raw, :gzipped)

    def initialize
      @lock = Road::Lock.new
      @entries = {}
    end

    def fetch(path, type)
      found = @lock.synchronize { @entries[path] }
      return found if found
      return nil unless File.file?(path)
      return nil if File.size(path) > MAX_BYTES

      raw = File.binread(path).freeze
      return nil if raw.bytesize > MAX_BYTES

      compressible = COMPRESSIBLE.any? { |prefix| type.start_with?(prefix) }
      gz = compressible && !raw.empty? ? Road::Gzip.compress(raw).freeze : ""
      entry = Entry.new(type, raw, gz)
      @lock.synchronize do
        @entries.delete(@entries.keys.first) if @entries.length >= MAX_ENTRIES
        @entries[path] ||= entry
      end
    end
  end

  module FrontendHelpers
    # Where the files in public/ are. Relative to the working directory by default.
    PUBLIC_DIR = ENV.fetch("PUBLIC_DIR", "public")
    FOREVER = "public, max-age=31536000, immutable"
    TYPES = {"mp3" => "audio/mpeg"}.freeze
    ASSETS = AssetCache.new

    def serve_asset(file)
      name = "assets/#{file}"
      not_found! unless Road.safe_path?(name)
      type = type_of(file)
      entry = header("range").nil? ? ASSETS.fetch("#{PUBLIC_DIR}/#{name}", type) : nil
      return public_file(name, type, FOREVER) if entry.nil?

      set_header "cache-control", FOREVER
      if entry.gzipped.empty?
        res.file(entry.type, entry.raw)
      else
        set_header "vary", "accept-encoding"
        if Road::Gzip.accepted?(header("accept-encoding"))
          set_header "content-encoding", "gzip"
          res.file(entry.type, entry.gzipped)
        else
          res.file(entry.type, entry.raw)
        end
      end
      nil
    end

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

    not_found { error_page(404) }
    error { |_error| text("Internal Server Error") unless error_page(500) }

    get("/assets/*file") { |file| serve_asset(file) }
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
        "screenshots" => %w[android-chat android-sidebar android-dark-mode].map do |name|
          {"src" => Views.asset("screenshots/#{name}.png"), "sizes" => "1080x2400", "form_factor" => "narrow"}
        end
      })
      nil
    end
  end
end
