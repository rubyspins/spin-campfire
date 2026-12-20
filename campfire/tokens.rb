require "openssl"
require "spin_memo"
require_relative "rails_ids"

module Campfire
  # Signed values for avatar links, mentions, streams and transfers.
  module Tokens
    extend self

    KEY = OpenSSL::HMAC.digest("SHA256", ENV.fetch("SECRET_KEY_BASE"), "campfire.signed-identifiers.v1")
    AVATARS = SpinMemo::Slots.new(1024, bytes: 256)

    def generate(value, purpose, expires_at = 0)
      payload = ["#{expires_at}:#{value}"].pack("m0").tr("+/", "-_").delete("=")
      "#{payload}--#{signature(payload, purpose)}"
    end

    def verify(token, purpose)
      payload, mac = split(token)
      return "" unless same?(mac, signature(payload, purpose))

      expires_at, value = decode64(payload).split(":", 2)
      expires_at.to_i > 0 && expires_at.to_i <= Time.now.to_i ? "" : value.to_s
    end

    def split(token)
      payload, _, mac = token.bytesize > 4096 ? ["", "", ""] : token.partition("--")
      [payload, mac]
    end

    def same?(one, other) = one.bytesize == other.bytesize && OpenSSL.fixed_length_secure_compare(one, other)
    def password_tail(digest) = digest.length >= 29 ? digest[19, 10].to_s : ""
    def signature(payload, purpose) = OpenSSL::HMAC.hexdigest("SHA256", KEY, "#{purpose}:#{payload}")
    def mention(user_id) = RailsIds.mention_sgid(user_id)
    def avatar_token(user_id) = AVATARS.fetch(user_id) { generate(user_id.to_s, "avatar").freeze }

    def decode64(text)
      padded = text.tr("-_", "+/").delete("=")
      (padded + "=" * (-padded.length % 4)).unpack1("m0").to_s.force_encoding(Encoding::UTF_8)
    rescue ArgumentError
      ""
    end

    def mentioned_user(sgid)
      id = RailsIds.mentioned_user(sgid)
      id > 0 ? id : verify(sgid, "mention").to_i
    end

    def avatar_user(token)
      id = token.start_with?("eyJfcmFpbHMi") ? RailsIds.avatar_user(token) : 0
      return id if id > 0

      id = verify(token, "avatar").to_i
      id > 0 ? id : RailsIds.avatar_user(token)
    end
  end
end
