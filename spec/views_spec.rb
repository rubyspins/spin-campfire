require "spec_helper"
require "nokogiri"
require "open3"

# spec/templates.rb prints every template with sample data.
module ViewsHelpers
  ROOT = Server::ROOT
  NATIVE = ENV["CAMPFIRE_RUNTIME"] == "native"
  # Transfer links hold an expiry time, so two runs differ there and in their QR codes.
  VARIES = %r{(session/transfers|qr_code)/[^"/]+}

  def self.render(*command)
    output, status = Open3.capture2e({ "SECRET_KEY_BASE" => "s" * 64, "LC_ALL" => "en_US.UTF-8" }, *command, chdir: ROOT)
    raise "spec/templates.rb failed:\n#{output[-2000..] || output}" unless status.success?

    output.force_encoding(Encoding::UTF_8).split(/^=== /).drop(1).to_h { |part| part.split("\n", 2) }
  end

  def self.cruby = @cruby ||= render("bundle", "exec", "ruby", "-I.", "spec/templates.rb")

  def self.pages = @pages ||= NATIVE ? render("build/test/templates") : cruby

  def pages = ViewsHelpers.pages

  # CRuby's Nokogiri also escapes < and > inside attributes. Browsers read both the same.
  def comparable(html) = html.gsub(VARIES, "").gsub("&amp;lt;", "&lt;").gsub("&amp;gt;", "&gt;")
end

include ViewsHelpers

describe "Views" do
  it "render every template" do
    templates = Dir.chdir("#{ROOT}/views") { Dir["**/*.erb"] }.map { |file| file.delete_suffix(".erb") }
    expect(templates - pages.keys.map { |name| name.split.first }).to be_empty
  end

  it "render the same HTML on both runtimes" do
    skip "compares the native run with CRuby" unless NATIVE
    ViewsHelpers.cruby.each { |name, html| expect(comparable(pages[name])).to(eq(comparable(html)), name) }
  end

  it "are well formed" do
    pages.each do |name, html|
      document = html.lstrip.start_with?("<!DOCTYPE") ? Nokogiri::HTML5(html, max_errors: 20) : Nokogiri::HTML5.fragment(html, max_errors: 20)
      errors = document.errors.reject { |error| error.to_s.include?("self-closing") }
      expect(errors.map(&:to_s)).to(be_empty, name)
    end
  end

  it "name push subscriptions as Rails does" do
    expect(pages["users/push_subscriptions/_push_subscription"]).to include("<strong>Safari 17.5 on iPhone</strong>")
  end

  it "escape names and clean stored messages" do
    all = pages.values.join
    ["Ada <Lovelace>", "<Engines>", "<nice>", "cat <1>", "A <title>", "alert(1)", "javascript:x", "</style>\" "].each { |raw| expect(all).not_to include(raw) }
  end

  it "render message bodies" do
    text = pages["messages/_message 1"]
    expect(text).to include(%(<a href="https://example.com/a?b=1&amp;c=2" target="_blank">https://example.com/a?b=1&amp;c=2</a>, or <a href="http://www.example.org"))
    expect(text).to include("<pre>https://left.alone</pre>")
    expect(pages["messages/_message 2"]).to include("message--emoji")
    expect(pages["messages/_message 3"]).to match(%r{data-sound-url-value="/assets/tada-\h+\.mp3"})
    mentions = pages["messages/_message 5"]
    expect(mentions).to include(%(<span class="mention" data-user-id="2"))
    expect(mentions).to include("Missing attachment")
    expect(pages["messages/_message 9"]).not_to include("<p>https://example.com/page</p>")
    expect(pages["messages/_message 12"]).to include(">https://example.com/page</a></p>")
    tweet = pages["messages/_message 13"]
    expect(tweet).not_to include("x.com/a/status")
    expect(tweet).to include("og-embed")
    expect(pages["messages/_message 9"][/presentation_message.*/m]).not_to match(/<figure|<actiontext-opengraph-embed|rel=/)
    expect(pages["messages/_message 14"]).to include("<table><tbody><tr><td>cell</td></tr></tbody></table>")
  end
end
