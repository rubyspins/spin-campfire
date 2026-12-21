require "openssl"

module Campfire
  # Rails' signed ids for mentions (GlobalID) and avatars (signed_id).
  module RailsIds
    extend self

    SGID_KEY = OpenSSL::PKCS5.pbkdf2_hmac(ENV.fetch("SECRET_KEY_BASE"), "signed_global_ids", 1000, 64, OpenSSL::Digest.new("SHA256"))
    SIGNED_ID_KEY = OpenSSL::PKCS5.pbkdf2_hmac(ENV.fetch("SECRET_KEY_BASE"), "active_record/signed_id", 1000, 64, OpenSSL::Digest.new("SHA256"))

    def mention_sgid(user_id)
      data = [%({"_rails":{"data":"gid://campfire/User/#{user_id}?expires_in","pur":"attachable"}})].pack("m0")
      "#{data}--#{OpenSSL::HMAC.hexdigest("SHA1", SGID_KEY, data)}"
    end

    def mentioned_user(sgid)
      json = Tokens.decode64(Tokens.split(sgid).first).b
      return 0 unless json.start_with?(%({"_rails":{))

      user_in(json.include?(%("data":)) ? json : Tokens.decode64(json[/"message":"([^"]*)"/, 1].to_s))
    end

    def avatar_user(token) = message(token, "SHA256", SIGNED_ID_KEY, "user/avatar")[/"data":(\d{1,18})(?!\d)/, 1].to_i

    def message(token, digest, key, purpose)
      data, mac = Tokens.split(token)
      return "" unless Tokens.same?(mac, OpenSSL::HMAC.hexdigest(digest, key, data))

      json = Tokens.decode64(data)
      json.start_with?(%({"_rails":{)) && json.include?(%("pur":"#{purpose}")) && !json.match?(/"exp":(?!null)/) ? json : ""
    end

    def user_in(text)
      gid = text.b.match(%r{gid://campfire/([^/]*)/(\d*)}n)
      gid && gid[1] == "User" && gid[2].to_s.length <= 18 ? gid[2].to_i : 0
    end
  end
end
