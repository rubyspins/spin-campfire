# frozen_string_literal: true

require "openssl"

module Campfire
  # Signed values for avatar links, mentions, streams and transfers. A token is valid only
  # for the purpose it was made for, so an avatar link can't sign anyone in.
  module Tokens
    extend self

    KEY = OpenSSL::HMAC.digest("SHA256", ENV.fetch("SECRET_KEY_BASE"), "campfire.signed-identifiers.v1")

    # expires_at is in seconds since the epoch. 0 never expires.
    def generate(value, purpose, expires_at = 0)
      payload = ["#{expires_at}:#{value}"].pack("m0").tr("+/", "-_").delete("=")
      "#{payload}--#{signature(payload, purpose)}"
    end

    # The signed value, or "" when the token is damaged, expired or made for something else.
    def verify(token, purpose)
      return "" if token.bytesize > 4096
      cut = token.index("--")
      return "" if cut.nil?
      payload = token[0, cut].to_s
      mac = token[cut + 2, token.length].to_s
      expected = signature(payload, purpose)
      return "" unless mac.bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(mac, expected)
      padded = payload.tr("-_", "+/") + "=" * ((4 - payload.length % 4) % 4)
      data = padded.unpack1("m0").to_s.force_encoding(Encoding::UTF_8)
      colon = data.index(":")
      return "" if colon.nil?
      expires_at = data[0, colon].to_i
      return "" if expires_at > 0 && expires_at <= Time.now.to_i
      data[colon + 1, data.length].to_s
    rescue ArgumentError
      ""
    end

    def signature(payload, purpose) = OpenSSL::HMAC.hexdigest("SHA256", KEY, "#{purpose}:#{payload}")
  end
end
