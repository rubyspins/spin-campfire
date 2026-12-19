# frozen_string_literal: true

require "road"

module Campfire
  # The address sign-in limits and bans go by, as Rails' request.remote_ip finds it. A request
  # straight from the internet is its socket's peer, whatever its headers say. One from a
  # private or loopback address came through a proxy, which names the client in
  # X-Forwarded-For (forwarded, Road's request.ip).
  module Addresses
    extend self

    def client(peer, forwarded) = (peer.empty? || Road.proxy_address?(peer)) ? forwarded : peer
  end
end
