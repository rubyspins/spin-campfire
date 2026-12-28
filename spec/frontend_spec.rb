require "nokogiri"
require "spec_helper"
require "digest"
require "json"

describe "Frontend" do
  context "assets" do
    it "serves and caches for a year every asset a page names" do
      pages = [get("/session/new").body, get("/rooms/1", as: sign_in("ada")).body].join
      paths = pages.scan(%r{/assets/[^"?]+}).uniq
      expect(paths.length).to(be > 60)
      paths.each do |path|
        res = get(path)
        expect(res.code).to(eq("200"), path)
        expect(res["cache-control"]).to eq("public, max-age=31536000, immutable")
      end
    end

    it "sends content types browsers accept" do
      manifest = JSON.parse(File.read("#{Server::ROOT}/public/assets/.manifest.json"))
      { "application.js" => "text/javascript", "base.css" => "text/css", "search.svg" => "image/svg+xml", "tada.mp3" => "audio/mpeg" }.each do |name, type|
        expect(get("/assets/#{manifest.fetch(name)}")["content-type"].start_with?(type)).to(be_truthy, name)
      end
    end

    it "keeps headers and range handling on warm files" do
      manifest = JSON.parse(File.read("#{Server::ROOT}/public/assets/.manifest.json"))
      path = "/assets/#{manifest.fetch("base.css")}"
      first = get(path, accept_encoding: "identity")
      warm = get("#{path}?v=1", accept_encoding: "identity")
      expect(warm.body).to eq(first.body)
      expect(warm["x-request-id"]).not_to eq(first["x-request-id"])
      expect(warm["cache-control"]).to eq("public, max-age=31536000, immutable")
      part = get(path, range: "bytes=0-7")
      expect([part.code, part.body]).to eq(["206", first.body.byteslice(0, 8)])
    end

    it "serves nothing outside the folder" do
      %w[/assets/../../deps.env /assets/%2e%2e/%2e%2e/deps.env /assets/missing.js /assets/].each { |path| expect(get(path).code).to(eq("404"), path) }
    end
  end

  it "allows exactly the inline scripts in its policy" do
    res = get("/session/new")
    policy = res["content-security-policy"]
    Nokogiri::HTML5(res.body).css("script").each do |script|
      expect(policy).to include("'sha256-#{Digest::SHA256.base64digest(script.text)}'")
    end
    expect(policy).not_to match(/script-src[^;]*unsafe/)
  end

  it "serves the service worker and the manifest" do
    expect(get("/service-worker.js")["content-type"]).to match(/javascript/)
    manifest = JSON.parse(get("/webmanifest").body)
    manifest["icons"].each { |icon| expect(get(icon["src"])["content-type"]).to eq("image/png") }
  end

  context "avatars" do
    it "need a signed link" do
      ada = sign_in("ada")
      link = get("/rooms/1", as: ada).body[%r{/users/[^"/]+--\h+/avatar}]
      res = get(link, as: ada)
      expect(res["content-type"]).to eq("image/svg+xml")
      expect(res.body).to include(">A</text>")
      expect(get(link.sub("--", "--0"), as: ada).code).to eq("404")
      expect(get("/users/1/avatar", as: ada).code).to eq("404")
    end

    it "check the session even when the avatar is warm" do
      ada = sign_in("ada")
      eve = sign_in("eve")
      link = get("/rooms/1", as: ada).body[%r{/users/[^"/]+--\h+/avatar}]
      3.times { expect(get(link, as: ada).code).to eq("200") }
      expect(Server.log).not_to include("cached_get lookup") # the event loop's own lookup failed
      expect(get(link, as: "#{ada}x")["location"]).to eq("/session/new")
      expect(get(link)["location"]).to eq("/session/new")
      delete("/session", as: ada)
      expect(get(link, as: eve).code).to eq("200")
      expect(get(link, as: ada)["location"]).to eq("/session/new")
    end

    it "revalidate warm avatars only for a verified session" do
      ada = sign_in("ada")
      link = get("/rooms/1", as: ada).body[%r{/users/[^"/]+--\h+/avatar}]
      first = get(link, as: ada)
      warm = get("#{link}?v=1", as: ada)
      expect(warm.body).to eq(first.body)
      %w[etag cache-control content-type content-security-policy].each { |key| expect(warm[key]).to eq(first[key]) }
      expect(get(link, as: ada, if_none_match: warm["etag"]).code).to eq("304")
      expect(get(link, if_none_match: warm["etag"])["location"]).to eq("/session/new")
      expect(get(link.sub("--", "--0"), as: ada).code).to eq("404")
    end

    it "open from Rails' signed ids" do
      ada = sign_in("ada")
      # Signed by Rails 8 for user 1 (Ada) with SECRET_KEY_BASE "s" * 64, as Rails' pages link avatars.
      rails = "eyJfcmFpbHMiOnsiZGF0YSI6MSwicHVyIjoidXNlci9hdmF0YXIifX0--1ffffbe5eb60a5dc275b43173094b10a5513390a65d6b45510bed9af4a237eb2"
      expect(get("/users/#{rails}/avatar", as: ada).body).to include(">A</text>")
      expect(get("/users/#{rails.sub("--1", "--2")}/avatar", as: ada).code).to eq("404")
    end
  end
end
