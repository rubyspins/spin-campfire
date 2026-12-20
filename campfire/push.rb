require "json"
require "openssl"
require "uri"

module Campfire
  # Web Push: the message encryption of RFC 8291 and the VAPID signature of RFC 8292,
  # written from the RFCs. Only calls that CRuby and Spinel's openssl spell the same way:
  # the ECDH is a point multiplied by a scalar, and the signature is CRuby's DER, unpacked.
  # Push is on when VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY hold a matching P-256 key pair,
  # base64url, as browsers and the web-push gem write them.
  module Push
    extend self

    CURVE = "prime256v1"
    RECORD_SIZE = "\x00\x00\x10\x00".b # 4096: one record holds any notification
    # Rails' Push::Subscription: the push services browsers use, and their subdomains.
    HOSTS = %w[jmt17.google.com fcm.googleapis.com updates.push.services.mozilla.com web.push.apple.com notify.windows.com].freeze
    # How long a push service keeps a notification for a device that is off. The web-push gem's.
    TTL = 2_419_200
    EXCERPT = 200

    # Empty when push is off. Read once: the keys don't change while the server runs.
    def public_key = KEYS[0]
    def private_key = KEYS[1]
    def enabled? = !public_key.empty?

    # A browser's endpoint must be one of HOSTS over https on the usual port.
    def permitted_endpoint?(url)
      return false if url.bytesize > 2000 || !url.start_with?("https://")

      uri = URI(url)
      uri.scheme == "https" && uri.port == 443 && uri.userinfo.nil? && push_host?(uri.host.to_s.downcase)
    rescue URI::InvalidURIError
      false
    end

    def push_host?(host) = HOSTS.any? { |allowed| host == allowed || host.end_with?(".#{allowed}") }

    # A browser's p256dh key is a point on the curve, its auth secret 16 bytes.
    def valid_keys?(p256dh, auth)
      return false unless decode64(auth).bytesize == 16

      point = decode64(p256dh)
      return false unless point.bytesize == 65 && point.getbyte(0) == 4

      OpenSSL::PKey::EC::Point.new(group, point)
      true
    rescue OpenSSL::PKey::EC::Point::Error, OpenSSL::PKey::PKeyError, ArgumentError
      false
    end

    # The JSON the service worker shows: Rails' WebPush::Notification.
    def notification(title, body, path, badge, room_id, sent_at)
      data = {"path" => path, "badge" => badge}
      data["room_id"] = room_id if room_id > 0
      data["at"] = sent_at if sent_at > 0
      JSON.generate({"title" => title, "options" => {"body" => body, "icon" => "/account/logo", "data" => data}})
    end

    # Rails' truncate(200, omission: "…").
    def excerpt(text)
      text.length > EXCERPT ? "#{text[0, EXCERPT - 1]}…" : text
    end

    # RFC 8291: the request body for one subscription. salt and the server's scalar are
    # random; tests pass the RFC's.
    def encrypt(message, p256dh, auth, salt = OpenSSL::Random.random_bytes(16), scalar = random_scalar)
      client = decode64(p256dh)
      server = group.generator.mul(scalar).to_octet_string(:uncompressed)
      ikm = input_key(client, server, scalar, decode64(auth))
      key = hkdf(ikm, salt, "Content-Encoding: aes128gcm\x00".b, 16)
      nonce = hkdf(ikm, salt, "Content-Encoding: nonce\x00".b, 12)
      salt + RECORD_SIZE + "\x41".b + server + seal(message, key, nonce)
    end

    # The keying material both sides derive from their shared point and the auth secret.
    def input_key(client, server, scalar, auth)
      shared = OpenSSL::PKey::EC::Point.new(group, client).mul(scalar).to_octet_string(:uncompressed).byteslice(1, 32)
      hkdf(shared, auth, "WebPush: info\x00".b + client + server, 32)
    end

    # One padded record, then its tag.
    def seal(message, key, nonce)
      cipher = OpenSSL::Cipher.new("aes-128-gcm")
      cipher.encrypt
      cipher.key = key
      cipher.iv = nonce
      cipher.auth_data = ""
      sealed = cipher.update(message.b + "\x02".b) + cipher.final
      sealed + cipher.auth_tag
    end

    # RFC 8292: the Authorization header for a push service, valid for 12 hours.
    def authorization(endpoint, subject, now = Time.now.to_i)
      uri = URI(endpoint)
      origin = uri.port == uri.default_port ? "#{uri.scheme}://#{uri.host}" : "#{uri.scheme}://#{uri.host}:#{uri.port}"
      claims = JSON.generate({"aud" => origin, "exp" => now + (12 * 3600), "sub" => subject})
      input = "#{encode64('{"typ":"JWT","alg":"ES256"}')}.#{encode64(claims)}"
      "vapid t=#{input}.#{encode64(sign(input))}, k=#{public_key}"
    end

    # ES256: the r and s of CRuby's DER signature, 32 bytes each.
    def sign(input)
      der = signing_key.sign("SHA256", input)
      r_size = der.getbyte(3)
      r = der.byteslice(4, r_size)
      s = der.byteslice(6 + r_size, der.getbyte(5 + r_size))
      field(r) + field(s)
    end

    def encode64(bytes) = [bytes].pack("m0").tr("+/", "-_").delete("=")

    def decode64(text)
      padded = text.to_s.tr("-_", "+/").delete("=")
      padded += "=" * ((4 - (padded.length % 4)) % 4)
      padded.unpack1("m0").to_s.b
    rescue ArgumentError
      "".b
    end

    def group = OpenSSL::PKey::EC::Group.new(CURVE)

    def hkdf(ikm, salt, info, length) = OpenSSL::KDF.hkdf(ikm, salt: salt, info: info, length: length, hash: "SHA256")

    # 32 big-endian bytes as an Integer. Through OpenSSL::BN, since String#to_i(16) stops at
    # 64 bits when compiled.
    def number(bytes) = OpenSSL::BN.new(bytes, 2).to_i

    def random_scalar
      order = group.order.to_i
      loop do
        scalar = number(OpenSSL::Random.random_bytes(32))
        return scalar if scalar > 0 && scalar < order
      end
    end

    # The VAPID key as SEC1 DER, which OpenSSL::PKey::EC.new reads on both rubies.
    def signing_key
      der = "\x30\x77\x02\x01\x01\x04\x20".b + decode64(private_key) +
            "\xa0\x0a\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\xa1\x44\x03\x42\x00".b + decode64(public_key)
      OpenSSL::PKey::EC.new(der)
    end

    # A DER integer as 32 bytes: without its sign byte, padded on the left.
    def field(bytes)
      bytes = bytes.byteslice(1, bytes.bytesize - 1) while bytes.bytesize > 32 && bytes.getbyte(0) == 0
      ("\x00".b * (32 - bytes.bytesize)) + bytes
    end

    # [public, private] when the two settings make a key pair, else ["", ""]. A setting that
    # is wrong is said once at start, without the keys.
    def read_keys(public_text, private_text)
      return ["", ""] if public_text.empty? && private_text.empty?

      point = decode64(public_text)
      scalar = decode64(private_text)
      if point.bytesize == 65 && scalar.bytesize == 32
        made = group.generator.mul(number(scalar)).to_octet_string(:uncompressed)
        return [public_text, private_text] if made == point
      end
      warn "Web Push is off: VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY are not a P-256 key pair"
      ["", ""]
    rescue OpenSSL::OpenSSLError, ArgumentError
      warn "Web Push is off: VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY are not a P-256 key pair"
      ["", ""]
    end

    KEYS = read_keys(ENV.fetch("VAPID_PUBLIC_KEY", "").strip, ENV.fetch("VAPID_PRIVATE_KEY", "").strip).freeze
  end
end
