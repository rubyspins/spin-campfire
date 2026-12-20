require "json"
require "nokogiri"
require "openssl"
require "socket"

module Campfire
  # Link previews. The composer posts a pasted link, and the server fetches the page and reads
  # its OpenGraph title, description and image, as Rails' Opengraph models do. Anyone signed in
  # picks the address, so each name is looked up once, every address it has must be public, and
  # the connection goes to the address that was checked. Each redirect is checked again.
  module OpenGraph
    extend self

    DEADLINE = 5.0 # seconds for the whole preview, the image check included
    MAX_BYTES = 5 * 1024 * 1024
    MAX_HEAD = 32 * 1024
    MAX_REDIRECTS = 5
    MAX_URL = 2000
    MAX_TITLE = 300
    MAX_DESCRIPTION = 600
    PORTS = {"http" => 80, "https" => 443}.freeze
    IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp].freeze
    TWITTER = %w[twitter.com www.twitter.com x.com www.x.com].freeze
    FILES = /\.(?:zip|tar|gz|bz2|xz|rar|7z|dmg|exe|msi|pkg|deb|iso|jpe?g|png|gif|bmp|mp4|mov|avi|mkv|wmv|flv|heic|heif|mp3|wav|ogg|aac|wma|webm|ogv|mpe?g)\z/i
    HOST = /\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\z/
    # Private, loopback, link-local, shared, documentation, benchmark, multicast and reserved
    # IPv4 networks, and Azure's host address, as [first address, prefix length].
    IPV4_REFUSED = [[0x00000000, 8], [0x0a000000, 8], [0x64400000, 10], [0x7f000000, 8], [0xa83f8110, 32],
                    [0xa9fe0000, 16], [0xac100000, 12], [0xc0000000, 24], [0xc0000200, 24], [0xc0586300, 24], [0xc0a80000, 16],
                    [0xc6120000, 15], [0xc6336400, 24], [0xcb007100, 24], [0xe0000000, 4], [0xf0000000, 4]].freeze

    # A page that broke a limit: too slow, too large, or not HTTP.
    class Refused < StandardError; end

    # A link to fetch. Only http and https on their usual ports, so it needs no port.
    class Link
      attr_reader :scheme, :host, :target

      def initialize(scheme, host, target)
        @scheme = scheme
        @host = host
        @target = target
      end

      def port = PORTS.fetch(@scheme)
      def authority = @host.include?(":") ? "[#{@host}]" : @host
      def to_s = "#{@scheme}://#{authority}#{@target}"
    end

    class Response
      attr_reader :status, :headers, :body

      def initialize(status, headers, body)
        @status = status
        @headers = headers
        @body = body
      end

      # The media type without its parameters, as Net::HTTP's content_type gives it.
      def type = @headers.fetch("content-type", "").split(";").first.to_s.strip.downcase
      def location = @headers.fetch("location", "")
    end

    # The JSON the composer reads, or nil when there is nothing to show.
    def preview(url)
      deadline = clock + DEADLINE
      link = parse(url)
      return nil if link.nil? || link.target.split("?").first.to_s.match?(FILES)

      page = link
      page = Link.new(link.scheme, "fxtwitter.com", link.target) if TWITTER.include?(link.host) && link.target != "/"
      response = fetch(page, "GET", deadline)
      return nil if response.nil? || response.status != 200 || response.type != "text/html"

      found = meta(response.body)
      title = clean(found.fetch("title", ""), MAX_TITLE)
      description = clean(found.fetch("description", ""), MAX_DESCRIPTION)
      return nil if title.empty? || description.empty?

      canonical = parse(found.fetch("url", ""))
      canonical = nil if !canonical.nil? && address(canonical).empty?
      image = parse(found.fetch("image", ""))
      image = nil if !image.nil? && !image?(image, deadline)
      JSON.generate({"title" => title, "url" => canonical.nil? ? link.to_s : canonical.to_s,
        "image" => image.nil? ? nil : image.to_s, "description" => description})
    end

    # A Link for an absolute http or https URL, or nil. No user or password, no other port,
    # and a host name in plain ASCII or an IP address.
    def parse(url)
      return nil if url.bytesize > MAX_URL || !url.valid_encoding?

      m = url.strip.match(%r{\A(https?)://([^/?#\\]*)([^#]*)}i)
      return nil if m.nil?

      scheme = m[1].to_s.downcase
      authority = m[2].to_s
      rest = m[3].to_s
      return nil if authority.include?("@") || authority.empty?

      host = authority
      port = ""
      if authority.start_with?("[")
        close = authority.index("]")
        return nil if close.nil?

        host = authority[1, close - 1].to_s
        port = authority[(close + 1)..].to_s
        return nil unless host.match?(/\A[0-9a-fA-F:.]+\z/) && host.include?(":")
      elsif authority.include?(":")
        colon = authority.index(":").to_i
        host = authority[0, colon].to_s
        port = authority[colon..].to_s
      end
      return nil unless port.empty? || port == ":" || port == ":#{PORTS.fetch(scheme)}"

      host = host.downcase.delete_suffix(".")
      return nil unless host.include?(":") || (host.bytesize <= 253 && host.match?(HOST))

      target = rest.start_with?("/") ? rest : "/#{rest}"
      target = escape(target)
      return nil if target.match?(/[\x00-\x20\x7f]/)

      Link.new(scheme, host, target)
    end

    # Bytes outside printable ASCII, percent-encoded, as browsers send them.
    def escape(text)
      return text if text.ascii_only?

      out = +""
      text.each_byte { |byte| out << (byte > 0x7e ? format("%%%02X", byte) : byte.chr) }
      out
    end

    # Where a redirect goes from link, or nil for anything but http and https.
    def follow(link, location)
      location = location.strip
      return parse(location) if location.match?(%r{\Ahttps?://}i)
      return nil if location.empty? || location.match?(/\A[a-z][a-z0-9+.-]*:/i)
      return parse("#{link.scheme}:#{location}") if location.start_with?("//")
      return parse("#{link.scheme}://#{link.authority}#{location}") if location.start_with?("/")

      path = link.target.split("?").first.to_s
      parse("#{link.scheme}://#{link.authority}#{path[0, path.rindex("/").to_i + 1]}#{location}")
    end

    # The response at the end of at most MAX_REDIRECTS redirects, or nil.
    def fetch(link, verb, deadline)
      (MAX_REDIRECTS + 1).times do
        ip = address(link)
        return nil if ip.empty?

        response = exchange(link, ip, verb, deadline)
        return response unless response.status >= 300 && response.status < 400 && !response.location.empty?

        link = follow(link, response.location)
        return nil if link.nil?
      end
      nil
    rescue SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Refused
      nil
    end

    def image?(link, deadline)
      response = fetch(link, "HEAD", deadline)
      !response.nil? && response.status == 200 && IMAGE_TYPES.include?(response.type)
    end

    # The one address to connect to: the first the name has when every one is public, else "".
    def address(link)
      tested = tested(link)
      return tested.split(":").first.to_s unless tested.empty?
      return (public_address?(link.host) ? link.host : "") if link.host.include?(":") || link.host.match?(/\A[0-9.]+\z/)

      rows = Socket.getaddrinfo(link.host, link.port, nil, Socket::SOCK_STREAM)
      ips = rows.map { |row| row[3].to_s }.uniq
      return "" if ips.empty? || !ips.all? { |ip| public_address?(ip) }

      ips.first.to_s
    rescue SocketError, SystemCallError
      ""
    end

    def connect_port(link)
      tested = tested(link)
      tested.empty? ? link.port : tested.split(":").last.to_s.to_i
    end

    # CAMPFIRE_UNFURL_CONNECT_TO="name=ip:port,..." sends those names to a local server instead.
    # For tests only: it skips the address check for the names it lists.
    def tested(link)
      ENV.fetch("CAMPFIRE_UNFURL_CONNECT_TO", "").split(",").each do |pair|
        from, to = pair.split("=", 2)
        return to.to_s if from == link.host
      end
      ""
    end

    def public_address?(ip)
      return public_ipv6?(ip) if ip.include?(":")

      n = ipv4(ip)
      !n.nil? && IPV4_REFUSED.none? { |net| within?(n, net[0], net[1]) }
    end

    def within?(n, first, bits) = (n >> (32 - bits)) == (first >> (32 - bits))

    # A dotted quad as an Integer, or nil.
    def ipv4(text)
      parts = text.split(".", -1)
      return nil unless parts.size == 4 && parts.all? { |part| part.match?(/\A\d{1,3}\z/) && part.to_i <= 255 }

      parts.reduce(0) { |n, part| (n << 8) | part.to_i }
    end

    # Only global unicast (2000::/3) outside the special ranges inside it. IPv4 inside IPv6
    # (mapped, or NAT64's well-known prefix) is checked as IPv4. Zones and the rest are refused.
    def public_ipv6?(text)
      groups = ipv6(text)
      return false if groups.nil?

      embedded = ((groups[6] << 16) | groups[7])
      return public_address?(dotted(embedded)) if groups[0, 6] == [0, 0, 0, 0, 0, 0xffff]
      return public_address?(dotted(embedded)) if groups[0, 6] == [0x64, 0xff9b, 0, 0, 0, 0]
      return false unless (groups[0] & 0xe000) == 0x2000
      return false if groups[0] == 0x2001 && (groups[1] < 0x200 || groups[1] == 0xdb8)
      return false if groups[0] == 0x2002 || (groups[0] == 0x3fff && groups[1] < 0x1000)

      true
    end

    def dotted(n) = [n >> 24, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff].join(".")

    # Eight 16-bit groups, or nil. Takes "::" and a dotted quad at the end.
    def ipv6(text)
      return nil if text.include?("%") || !text.match?(/\A[0-9a-fA-F:.]+\z/) || text.scan("::").size > 1

      tail = []
      if text.include?(".")
        last = text.rindex(":")
        return nil if last.nil?

        n = ipv4(text[(last + 1)..].to_s)
        return nil if n.nil?

        tail = [n >> 16, n & 0xffff]
        text = text[0, last + 1].to_s
        text = text.delete_suffix(":") unless text.end_with?("::")
      end
      halves = text.split("::", -1)
      front = halves[0].to_s.empty? ? [] : halves[0].to_s.split(":", -1)
      back = halves.size > 1 && !halves[1].to_s.empty? ? halves[1].to_s.split(":", -1) : []
      return nil unless (front + back).all? { |group| group.match?(/\A[0-9a-fA-F]{1,4}\z/) }

      count = front.size + back.size + tail.size
      return nil if halves.size == 1 ? count != 8 : count > 7

      middle = Array.new(8 - count, 0)
      front.map { |group| group.to_i(16) } + (halves.size > 1 ? middle : []) + back.map { |group| group.to_i(16) } + tail
    end

    # The OpenGraph values in a page's meta tags; later tags win, as in Rails.
    def meta(body)
      html = body.dup.force_encoding(Encoding::UTF_8)
      html = html.scrub("") unless html.valid_encoding?
      found = {}
      Nokogiri::HTML(html).css("meta").each do |node|
        name = node["property"].to_s
        name = node["name"].to_s if name.empty?
        next unless name.start_with?("og:")

        key = name.delete_prefix("og:")
        content = node["content"].to_s
        found[key] = content if %w[title url image description].include?(key) && !content.strip.empty?
      end
      found
    end

    # Plain text: tags and entities read as a browser would, spaces and controls made single spaces.
    def clean(value, limit)
      text = Nokogiri::HTML5.fragment(value).text.gsub(/[[:space:][:cntrl:]]+/, " ").strip
      text.length > limit ? "#{text[0, limit - 1]}…" : text
    end

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # One request on its own connection, read until the server closes it or a limit is reached.
    def exchange(link, ip, verb, deadline)
      left = deadline - clock
      raise Refused, "out of time" if left <= 0

      wire = Wire.new(TCPSocket.new(ip, connect_port(link), connect_timeout: left), deadline)
      begin
        wire.secure(link.host) if link.scheme == "https"
        wire.write("#{verb} #{link.target} HTTP/1.1\r\nHost: #{link.authority}\r\nUser-Agent: Ruby\r\nAccept: */*\r\n" \
          "Accept-Encoding: identity\r\nConnection: close\r\n\r\n")
        head = wire.read_head
        lines = head.split("\r\n")
        status = lines.first.to_s.split(" ")[1].to_s.to_i
        headers = {}
        lines.drop(1).each do |line|
          name, value = line.split(":", 2)
          headers[name.to_s.strip.downcase] = value.to_s.strip unless value.nil?
        end
        response = Response.new(status, headers, "")
        body = verb == "GET" && status == 200 && response.type == "text/html" ? wire.read_body(headers) : ""
        Response.new(status, headers, body)
      ensure
        wire.close
      end
    end

    # A connection with one deadline for every wait on it.
    class Wire
      def initialize(socket, deadline)
        @socket = socket
        @tls = nil
        @deadline = deadline
        @buffer = "".b
      end

      def secure(host)
        context = OpenSSL::SSL::SSLContext.new
        context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)
        tls = OpenSSL::SSL::SSLSocket.new(@socket, context)
        tls.hostname = host
        tls.sync_close = true
        @tls = tls
        loop do
          state = tls.connect_nonblock(exception: false)
          break unless state == :wait_readable || state == :wait_writable

          wait(state == :wait_writable)
        end
      end

      def write(data)
        until data.empty?
          sent = @tls.nil? ? @socket.write_nonblock(data, exception: false) : @tls.write_nonblock(data, exception: false)
          if sent.is_a?(Integer)
            data = data.byteslice(sent, data.bytesize - sent).to_s
          else
            raise IOError, "closed" if sent.nil?

            wait(sent == :wait_writable)
          end
        end
      end

      # The status line and headers.
      def read_head
        until (ends = @buffer.index("\r\n\r\n"))
          raise Refused, "headers too large" if @buffer.bytesize > MAX_HEAD
          raise Refused, "no headers" unless more
        end
        head = @buffer.byteslice(0, ends).to_s
        @buffer = @buffer.byteslice(ends + 4, @buffer.bytesize - ends - 4).to_s
        head.force_encoding(Encoding::BINARY)
      end

      # The body, chunked or not, or Refused when it runs past MAX_BYTES.
      def read_body(headers)
        if headers.fetch("transfer-encoding", "").downcase.include?("chunked")
          chunked
        else
          length = headers.fetch("content-length", "")
          limit = length.match?(/\A\d+\z/) ? length.to_i : -1
          raise Refused, "too large" if limit > MAX_BYTES

          while limit < 0 || @buffer.bytesize < limit
            raise Refused, "too large" if @buffer.bytesize > MAX_BYTES
            break unless more
          end
          limit < 0 ? @buffer : @buffer.byteslice(0, limit).to_s
        end
      end

      def chunked
        body = "".b
        loop do
          until (ends = @buffer.index("\r\n"))
            raise Refused, "chunk header too large" if @buffer.bytesize > 1024
            raise Refused, "cut short" unless more
          end
          size = @buffer.byteslice(0, ends).to_s.split(";").first.to_s.strip.to_i(16)
          raise Refused, "too large" if body.bytesize + size > MAX_BYTES

          @buffer = @buffer.byteslice(ends + 2, @buffer.bytesize - ends - 2).to_s
          return body if size == 0

          while @buffer.bytesize < size + 2
            raise Refused, "cut short" unless more
          end
          body << @buffer.byteslice(0, size).to_s
          @buffer = @buffer.byteslice(size + 2, @buffer.bytesize - size - 2).to_s
        end
      end

      def close
        @tls.nil? ? @socket.close : @tls.close
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        nil
      end

      private

      # Reads what has arrived into the buffer. False when the server has closed.
      def more
        loop do
          data = @tls.nil? ? @socket.read_nonblock(16_384, exception: false) : @tls.read_nonblock(16_384, exception: false)
          return false if data.nil?

          if data.is_a?(String)
            @buffer << data
            return true
          end
          wait(data == :wait_writable)
        end
      end

      def wait(writing)
        left = @deadline - OpenGraph.clock
        raise Refused, "out of time" if left <= 0

        ready = writing ? IO.select(nil, [@socket], nil, left) : IO.select([@socket], nil, nil, left)
        raise Refused, "out of time" if ready.nil?
      end
    end
  end
end
