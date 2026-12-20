require "openssl"
require "spin_memo"
require_relative "rails_ids"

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
      payload, mac = split(token)
      return "" unless same?(mac, signature(payload, purpose))

      expires_at, value = decode64(payload).split(":", 2)
      expired = expires_at.to_i > 0 && expires_at.to_i <= Time.now.to_i
      expired ? "" : value.to_s
    end

    # What was signed and its signature, around "--". Longer than any token made here or by Rails: empty.
    def split(token)
      payload, _, mac = token.bytesize > 4096 ? ["", "", ""] : token.partition("--")
      [payload, mac]
    end

    # Equal, compared in constant time.
    def same?(one, other) = one.bytesize == other.bytesize && OpenSSL.fixed_length_secure_compare(one, other)

    # Standard or URL-safe Base64, padded or not, or "".
    def decode64(text)
      padded = text.tr("-_", "+/").delete("=")
      padded += "=" * (-padded.length % 4)
      padded.unpack1("m0").to_s.force_encoding(Encoding::UTF_8)
    rescue ArgumentError
      ""
    end

    # The end of a password digest's salt, as Rails' password_salt.last(10). A token that carries
    # it stops working when the password changes.
    def password_tail(digest) = digest.length >= 29 ? digest[19, 10].to_s : ""

    def signature(payload, purpose) = OpenSSL::HMAC.hexdigest("SHA256", KEY, "#{purpose}:#{payload}")

    # A mention's signed id in Rails' own form, so Rails reads the mentions this app writes.
    def mention(user_id) = RailsIds.mention_sgid(user_id)

    # The user a mention names, from Rails' form or this app's older one, or 0.
    def mentioned_user(sgid)
      id = RailsIds.mentioned_user(sgid)
      id > 0 ? id : verify(sgid, "mention").to_i
    end

    AVATARS = SpinMemo::Slots.new(1024, bytes: 256)

    def avatar_token(user_id) = AVATARS.fetch(user_id) { generate(user_id.to_s, "avatar").freeze }

    # The user an avatar link names, from this app's form or Rails' signed id, or 0.
    def avatar_user(token)
      if token.start_with?("eyJfcmFpbHMi")
        id = RailsIds.avatar_user(token)
        return id if id > 0
      end
      id = verify(token, "avatar").to_i
      id > 0 ? id : RailsIds.avatar_user(token)
    end
  end
end
