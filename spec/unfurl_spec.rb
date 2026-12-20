require "json"
require "spec_helper"

# Link previews against a small web server in this process. page.test and img.test reach it
# through CAMPFIRE_UNFURL_CONNECT_TO; every other name goes through the real address check.
module UnfurlHelpers
  PAGE = <<~HTML
    <html><head>
      <meta property="og:title" content="A &amp;amp; B &lt;b&gt;bold&lt;/b&gt;">
      <meta property="og:description" content="  Line one
        line two  ">
      <meta property="og:image" content="http://img.test/logo.png">
      <meta property="og:url" content="http://page.test/page">
    </head><body>Hello</body></html>
  HTML

  class Origin
    attr_reader :port

    def initialize
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @thread = Thread.new do
        loop do
          client = @server.accept
          Thread.new(client) { |socket| answer(socket) }
        end
      rescue IOError
        nil
      end
    end

    def stop
      @server.close
      @thread.join
    end

    private

    def answer(socket)
      head = +""
      head << socket.readpartial(4096) until head.include?("\r\n\r\n")
      verb, target = head.split(" ", 3)
      case target
      when "/page" then reply(socket, 200, "text/html; charset=utf-8", PAGE)
      when "/chunked" then chunked(socket)
      when "/logo.png" then reply(socket, 200, "image/png", verb == "HEAD" ? "" : "png")
      when "/plain" then reply(socket, 200, "text/plain", PAGE)
      when "/bare" then reply(socket, 200, "text/html", "<html><head><title>Bare</title></head></html>")
      when "/to-page" then redirect(socket, "/page")
      when "/to-private" then redirect(socket, "http://127.0.0.1:#{@port}/page")
      when "/to-localhost" then redirect(socket, "http://localhost/page")
      when "/to-mapped" then redirect(socket, "http://[::ffff:10.0.0.1]/page")
      when "/loop" then redirect(socket, "/loop")
      when "/endless" then endless(socket)
      when "/slow" then sleep 8
      else reply(socket, 404, "text/plain", "")
      end
    rescue IOError, SystemCallError
      nil
    ensure
      socket.close
    end

    def reply(socket, status, type, body)
      socket.write("HTTP/1.1 #{status} X\r\nContent-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
    end

    def redirect(socket, location)
      socket.write("HTTP/1.1 302 Found\r\nLocation: #{location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    end

    def chunked(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
      PAGE.scan(/.{1,40}/m).each { |part| socket.write("#{part.bytesize.to_s(16)}\r\n#{part}\r\n") }
      socket.write("0\r\n\r\n")
    end

    # A page that never ends: past the size limit the client hangs up.
    def endless(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n\r\n#{PAGE}")
      loop { socket.write("<p>#{"x" * 65_536}</p>") }
    end
  end

  # One worker with threads, so the slow preview and the other requests share it.
  def self.app
    @app ||= begin
      origin = Origin.new
      app = Server::Fresh.new("DISABLE_SSL" => "true", "WORKERS" => "1", "THREADS" => "4", "SPINEL_FIBER_STACK" => "1M",
        "CAMPFIRE_UNFURL_CONNECT_TO" => "page.test=127.0.0.1:#{origin.port},img.test=127.0.0.1:#{origin.port}")
      digest = BCrypt::Password.create(Server::PASSWORD, cost: 5).to_s
      app.db.execute("INSERT INTO accounts (name, join_code, created_at, updated_at) VALUES ('Campfire', 'code', ?, ?)", [Server::NOW, Server::NOW])
      app.db.execute("INSERT INTO users (name, email_address, password_digest, created_at, updated_at) VALUES ('Ada', 'ada@example.test', ?, ?, ?)",
        [digest, Server::NOW, Server::NOW])
      app.start
      SpinSpec.after_suite do
        app.stop
        origin.stop
      end
      app
    end
  end

  def port = app.port

  def unfurl(url, form: false)
    return call(:Post, "/unfurl_link", form: {url: url}) if form

    call(:Post, "/unfurl_link", body: JSON.generate(url: url), type: "application/json")
  end

  def call(method, path, form: nil, body: nil, type: nil, cookie: ada)
    req = Net::HTTP.const_get(method).new(path)
    req["cookie"] = cookie if cookie
    req.set_form_data(form) if form
    if body
      req.body = body
      req["content-type"] = type
    end
    res = Net::HTTP.start("127.0.0.1", port, read_timeout: 15) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    expect(res.code).not_to(eq("500"), "#{method} #{path}\n#{app.log.lines.last(5).join}")
    res
  end
end

include UnfurlHelpers

describe "Link previews" do
  let(:app) { UnfurlHelpers.app }
  let(:ada) do
    res = call(:Post, "/session", form: {email_address: "ada@example.test", password: Server::PASSWORD}, cookie: nil)
    expect(res.code).to eq("302")
    res["set-cookie"].split(";").first
  end

  it "shows a page with OpenGraph tags" do
    res = unfurl("http://page.test/page")
    expect(res.code).to(eq("200"), app.log)
    expect(JSON.parse(res.body)).to eq({"title" => "A & B bold", "url" => "http://page.test/page", "image" => "http://img.test/logo.png",
      "description" => "Line one line two"})
    expect(JSON.parse(unfurl("http://page.test/chunked").body)["title"]).to eq("A & B bold")
    expect(JSON.parse(unfurl("http://page.test/to-page").body)["title"]).to eq("A & B bold")
    expect(JSON.parse(unfurl("http://page.test/page", form: true).body)["title"]).to eq("A & B bold")
  end

  it "shows nothing for anything else" do
    ["http://page.test/plain", "http://page.test/bare", "http://page.test/missing", "http://page.test/photo.jpg",
     "ftp://page.test/page", "javascript:alert(1)", "http://page.test:8080/page", "http://ada@page.test/page",
     "http://page.test/loop", "not a link"].each do |url|
      expect(unfurl(url).code).to(eq("204"), url)
    end
  end

  it "never reaches private addresses" do
    ["http://127.0.0.1:#{port}/page", "http://10.1.2.3/", "http://169.254.169.254/latest/meta-data/", "http://0.0.0.0/",
     "http://192.168.1.1/", "http://100.64.0.1/", "http://[::1]/", "http://[fe80::1]/", "http://[fc00::1]/",
     "http://[::ffff:127.0.0.1]/", "http://[::ffff:7f00:1]/", "http://[64:ff9b::a00:1]/", "http://[2001:db8::1]/",
     "http://2130706433/", "http://127.1/", "http://localhost/page", "http://page.test/to-private",
     "http://page.test/to-localhost", "http://page.test/to-mapped"].each do |url|
      expect(unfurl(url).code).to(eq("204"), url)
    end
  end

  it "gives up on an endless body" do
    expect(unfurl("http://page.test/endless").code).to eq("204")
  end

  it "holds nobody up while a server is slow" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    slow = Thread.new { unfurl("http://page.test/slow") }
    sleep 0.5
    expect(call(:Get, "/up").code).to eq("200")
    expect(unfurl("http://page.test/page").code).to eq("200")
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to(be < 3)
    expect(slow.value.code).to eq("204")
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to(be < 7)
  end

  it "refuses bad requests" do
    expect(unfurl("  ").code).to eq("400")
    expect(call(:Post, "/unfurl_link", body: "{", type: "application/json").code).to eq("400")
    expect(call(:Post, "/unfurl_link", body: "[]", type: "application/json").code).to eq("400")
    expect(call(:Post, "/unfurl_link", body: JSON.generate(url: "http://page.test/page"), type: "application/json", cookie: nil).code).to eq("401")
  end
end
