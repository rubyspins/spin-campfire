require "openssl"

module Campfire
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
      json = Tokens.decode64(Tokens.split(sgid).first).b # anyone can write one, so it may not be UTF-8
      return 0 unless json.start_with?(%({"_rails":{))
      return user_in(json) if json.include?(%("data":))

      user_in(Tokens.decode64(json[/"message":"([^"]*)"/, 1].to_s))
    end

    def avatar_user(token)
      message(token, "SHA256", SIGNED_ID_KEY, "user/avatar")[/"data":(\d{1,18})(?!\d)/, 1].to_i
    end

    # The signed JSON when the signature, the purpose and any expiry hold, or "".
    def message(token, digest, key, purpose)
      data, mac = Tokens.split(token)
      return "" unless Tokens.same?(mac, OpenSSL::HMAC.hexdigest(digest, key, data))

      json = Tokens.decode64(data)
      return "" unless json.start_with?(%({"_rails":{)) && json.include?(%("pur":"#{purpose}"))

      # These ids never carry an expiry; one that does is refused rather than read.
      json.match?(/"exp":(?!null)/) ? "" : json
    end

    # The id in the first GlobalID, or 0 when it names any other model. 18 digits at most,
    # since a native Integer stops at 64 bits.
    def user_in(text)
      gid = text.b.match(%r{gid://campfire/([^/]*)/(\d*)}n)
      gid && gid[1] == "User" && gid[2].to_s.length <= 18 ? gid[2].to_i : 0
    end
  end
end
