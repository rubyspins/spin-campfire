require "spin_unfurl"
require_relative "../app"

module Campfire
  module UnfurlHelpers
    CONNECT_TO = ENV.fetch("CAMPFIRE_UNFURL_CONNECT_TO", "").split(",").to_h { |pair| pair.split("=", 2) }.freeze

    def unfurl_link
      url = header("content-type").to_s.downcase.start_with?("application/x-www-form-urlencoded") ? form["url"].to_s : json_url
      halt 400, { error: "url" } if url.strip.empty?

      found = SpinUnfurl.preview(url, rewrite: SpinUnfurl::TWITTER, connect_to: CONNECT_TO) || halt(204)
      json({ "title" => found.title, "url" => found.url, "image" => found.image, "description" => found.description })
    end

    def json_url
      params = json_body
      params.is_a?(Hash) && params["url"].is_a?(String) ? params["url"] : ""
    end
  end

  class App < Road
    extend UnfurlHelpers

    post("/unfurl_link") { unfurl_link }
  end
end
