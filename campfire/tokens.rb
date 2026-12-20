# frozen_string_literal: true

require "openssl"
require "road"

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

    AvatarSlot = Struct.new(:id, :token)
    AVATAR_SLOTS = 1024
    NO_AVATAR = AvatarSlot.new(-1, "").freeze
    AVATAR_LOCK = Road::Lock.new
    AVATAR_TOKENS = Array.new(AVATAR_SLOTS, NO_AVATAR)

    def avatar_token(user_id)
      slot = user_id % AVATAR_SLOTS
      entry = AVATAR_LOCK.synchronize { AVATAR_TOKENS[slot] }
      return entry.token if entry.id == user_id
      signed = generate(user_id.to_s, "avatar").freeze
      AVATAR_LOCK.synchronize { AVATAR_TOKENS[slot] = AvatarSlot.new(user_id, signed) }
      signed
    end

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

  # Rails' signed ids, which a database Rails wrote keeps in message bodies (mentions) and
  # its pages put in links (avatars). Rails derives each key from SECRET_KEY_BASE with
  # PBKDF2-HMAC-SHA256, 1000 rounds, 64 bytes, and signs the Base64 text before "--".
  #   mention: GlobalID, HMAC-SHA1, {"_rails":{"data":"gid://campfire/User/1?expires_in","pur":"attachable"}}
  #   avatar:  signed_id, HMAC-SHA256, URL-safe Base64 of {"_rails":{"data":1,"pur":"user/avatar"}}
  module RailsIds
    extend self

    SGID_KEY = OpenSSL::PKCS5.pbkdf2_hmac(ENV.fetch("SECRET_KEY_BASE"), "signed_global_ids", 1000, 64, OpenSSL::Digest.new("SHA256"))
    SIGNED_ID_KEY = OpenSSL::PKCS5.pbkdf2_hmac(ENV.fetch("SECRET_KEY_BASE"), "active_record/signed_id", 1000, 64, OpenSSL::Digest.new("SHA256"))
    USER_GID = "gid://campfire/User/"

    def mention_sgid(user_id)
      data = [%({"_rails":{"data":"#{USER_GID}#{user_id}?expires_in","pur":"attachable"}})].pack("m0")
      "#{data}--#{OpenSSL::HMAC.hexdigest("SHA1", SGID_KEY, data)}"
    end

    # The user a mention names, or 0. Like Rails' lib/rails_ext/action_text_attachables.rb, this
    # reads a User's id without checking the signature, so mentions survive a new
    # SECRET_KEY_BASE, and it reads the Marshal-era form Rails 7 wrote (the id inside a Base64
    # "message"). A mention only shows a person's name and avatar.
    def mentioned_user(sgid)
      return 0 if sgid.bytesize > 4096
      cut = sgid.index("--")
      json = decode64(cut.nil? ? sgid : sgid[0, cut].to_s)
      return 0 unless json.start_with?(%({"_rails":{))
      if json.include?(%("data":))
        at = json.index(%("data":"gid://campfire/))
        return at.nil? ? 0 : user_in_gid(json, at + 8)
      end
      at = json.index(%("message":"))
      return 0 if at.nil?
      stop = json.index("\"", at + 11)
      return 0 if stop.nil?
      marshaled = decode64(json[at + 11, stop - at - 11].to_s)
      at = marshaled.index("gid://campfire/")
      at.nil? ? 0 : user_in_gid(marshaled, at)
    end

    def avatar_user(token)
      json = message(token, "SHA256", SIGNED_ID_KEY, "user/avatar")
      at = json.index(%("data":))
      at.nil? ? 0 : leading_id(json, at + 7)
    end

    # The signed JSON when the signature, the purpose and any expiry hold, or "".
    def message(token, digest, key, purpose)
      return "" if token.bytesize > 4096
      cut = token.index("--")
      return "" if cut.nil?
      data = token[0, cut].to_s
      mac = token[cut + 2, token.length].to_s
      expected = OpenSSL::HMAC.hexdigest(digest, key, data)
      return "" unless mac.bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(mac, expected)
      json = decode64(data)
      return "" unless json.start_with?(%({"_rails":{)) && json.include?(%("pur":"#{purpose}"))
      # These ids never carry an expiry; one that does is refused rather than read.
      return "" if json.include?(%("exp":)) && !json.include?(%("exp":null))
      json
    rescue ArgumentError
      ""
    end

    # Standard or URL-safe Base64, padded or not, or "".
    def decode64(text)
      padded = text.tr("-_", "+/").delete("=")
      padded += "=" * ((4 - padded.length % 4) % 4)
      padded.unpack1("m0").to_s.force_encoding(Encoding::UTF_8)
    rescue ArgumentError
      ""
    end

    # The id of a "gid://campfire/User/ID" starting at from, or 0 for any other model.
    def user_in_gid(text, from)
      text[from, USER_GID.length] == USER_GID ? leading_id(text, from + USER_GID.length) : 0
    end

    # 18 digits at most: anyone can write a mention, and a native Integer stops at 64 bits.
    def leading_id(text, from)
      stop = from
      stop += 1 while stop < text.length && text[stop] >= "0" && text[stop] <= "9"
      (1..18).cover?(stop - from) ? text[from, stop - from].to_i : 0
    end
  end
end
