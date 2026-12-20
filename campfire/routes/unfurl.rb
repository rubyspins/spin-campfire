require "spin_unfurl"
require_relative "../app"

module Campfire
  module UnfurlHelpers
    # "name=ip:port,..." sends those names to a local server, with no address check. For tests only.
    CONNECT_TO = ENV.fetch("CAMPFIRE_UNFURL_CONNECT_TO", "").split(",").to_h { |pair| pair.split("=", 2) }.freeze

    # The composer sends {"url": ...} as JSON. A form field works too. Nothing to show is 204.
    def unfurl_link
      url = form_body?(header("content-type")) ? form["url"].to_s : json_url
      halt 400, {error: "url"} if url.strip.empty?

      found = SpinUnfurl.preview(url, rewrite: SpinUnfurl::TWITTER, connect_to: CONNECT_TO)
      halt 204 if found.nil?

      json({"title" => found.title, "url" => found.url, "image" => found.image, "description" => found.description})
    end

    def form_body?(type) = type.to_s.downcase.start_with?("application/x-www-form-urlencoded")

    def json_url
      params = json_body
      value = params.is_a?(Hash) ? params["url"] : nil
      value.is_a?(String) ? value : ""
    end
  end

  class App < Road
    extend UnfurlHelpers

    post("/unfurl_link") { unfurl_link }
  end
end
