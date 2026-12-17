# frozen_string_literal: true

require "json"
require_relative "../app"
require_relative "../opengraph"

module Campfire
  module UnfurlHelpers
    # The composer sends {"url": ...} as JSON. A form field works too. Nothing to show is 204.
    def unfurl_link
      url = form_body?(header("content-type")) ? form["url"].to_s : json_url
      halt 400, {error: "url"} if url.strip.empty?
      found = OpenGraph.preview(url)
      halt 204 if found.nil?
      json found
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
