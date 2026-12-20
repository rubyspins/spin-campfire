require "net/http"
require "openssl"
require "uri"

module Campfire
  module Jobs
    # Posts JSON to a bot's webhook. Net::HTTP follows no redirect.
    module WebhookClient
      extend self

      TIMEOUT = 7
      MAX_REPLY_BYTES = 1024 * 1024

      class TooLarge < StandardError; end

      Reply = Struct.new(:code, :content_type, :body)

      # The whole answer has TIMEOUT seconds, not each read.
      def post(url, json)
        uri = URI(url)
        request = Net::HTTP::Post.new(uri.request_uri)
        request["content-type"] = "application/json"
        request.body = json
        deadline = clock + TIMEOUT
        reply = nil
        connection(uri).start do |http|
          http.request(request) do |response|
            reply = Reply.new(response.code.to_s, response.content_type.to_s.downcase, read(response, deadline))
          end
        end
        reply
      end

      private

      def connection(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = TIMEOUT
        http.read_timeout = TIMEOUT
        http.write_timeout = TIMEOUT
        http
      end

      def read(response, deadline)
        raise TooLarge if response["content-length"].to_i > MAX_REPLY_BYTES

        body = +""
        response.read_body do |chunk|
          body << chunk
          raise TooLarge if body.bytesize > MAX_REPLY_BYTES
          raise Net::ReadTimeout if clock > deadline
        end
        body
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
