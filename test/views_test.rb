# frozen_string_literal: true

require "test_helper"
require "nokogiri"
require "open3"

# test/templates.rb prints every template with sample data.
class ViewsTest < Minitest::Test
  ROOT = Server::ROOT
  NATIVE = ENV["CAMPFIRE_RUNTIME"] == "native"
  # Transfer links hold an expiry time, so two runs differ there and in their QR codes.
  VARIES = %r{(session/transfers|qr_code)/[^"/]+}

  def self.render(*command)
    output, status = Open3.capture2e({"SECRET_KEY_BASE" => "s" * 64, "LC_ALL" => "en_US.UTF-8"}, *command, chdir: ROOT)
    raise "test/templates.rb failed:\n#{output[-2000..] || output}" unless status.success?
    output.force_encoding(Encoding::UTF_8).split(/^=== /).drop(1).to_h { |part| part.split("\n", 2) }
  end

  def self.cruby = @cruby ||= render("bundle", "exec", "ruby", "-I.", "-Ivendor/road", "test/templates.rb")
  def self.pages = @pages ||= NATIVE ? render("build/test/templates") : cruby

  def pages = self.class.pages

  def test_renders_every_template
    templates = Dir.chdir("#{ROOT}/views") { Dir["**/*.erb"] }.map { |file| file.delete_suffix(".erb") }
    assert_empty templates - pages.keys.map { |name| name.split(" ").first }
  end

  def test_both_runtimes_render_the_same_html
    skip "compares the native run with CRuby" unless NATIVE
    self.class.cruby.each { |name, html| assert_equal comparable(html), comparable(pages[name]), name }
  end

  def test_pages_are_well_formed
    pages.each do |name, html|
      document = name == "layouts/application" ? Nokogiri::HTML5(html, max_errors: 20) : Nokogiri::HTML5.fragment(html, max_errors: 20)
      errors = document.errors.reject { |error| error.to_s.include?("self-closing") }
      assert_empty errors.map(&:to_s), name
    end
  end

  def test_names_push_subscriptions_as_rails_does
    assert_includes pages["users/push_subscriptions/_push_subscription"], "<strong>Safari 17.5 on iPhone</strong>"
  end

  def test_escapes_names_and_cleans_stored_messages
    all = pages.values.join
    ["Ada <Lovelace>", "<Engines>", "<nice>", "cat <1>", "A <title>", "alert(1)", "javascript:x", "</style>\" "].each { |raw| refute_includes all, raw }
  end

  def test_renders_message_bodies
    text = pages["messages/_message 1"]
    assert_includes text, %(<a href="https://example.com/a?b=1&amp;c=2" target="_blank">https://example.com/a?b=1&amp;c=2</a>, or <a href="http://www.example.org")
    assert_includes text, "<pre>https://left.alone</pre>"
    assert_includes pages["messages/_message 2"], "message--emoji"
    assert_match %r{data-sound-url-value="/assets/tada-\h+\.mp3"}, pages["messages/_message 3"]
    mentions = pages["messages/_message 5"]
    assert_includes mentions, %(<span class="mention" data-user-id="2")
    assert_includes mentions, "Missing attachment"
    refute_includes pages["messages/_message 9"], "<p>https://example.com/page</p>"
    assert_includes pages["messages/_message 12"], ">https://example.com/page</a></p>"
    tweet = pages["messages/_message 13"]
    refute_includes tweet, "x.com/a/status"
    assert_includes tweet, "og-embed"
    refute_match(/<figure|<actiontext-opengraph-embed|rel=/, pages["messages/_message 9"][/presentation_message.*/m])
    assert_includes pages["messages/_message 14"], "<table><tbody><tr><td>cell</td></tr></tbody></table>"
  end

  private

  # CRuby's Nokogiri also escapes < and > inside attributes. Browsers read both the same.
  def comparable(html) = html.gsub(VARIES, "").gsub("&amp;lt;", "&lt;").gsub("&amp;gt;", "&gt;")
end
