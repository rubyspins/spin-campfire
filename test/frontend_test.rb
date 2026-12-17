# frozen_string_literal: true

require "test_helper"
require "digest"
require "json"

class FrontendTest < CampfireTest
  def test_every_asset_a_page_names_is_served_and_cached_for_a_year
    pages = [get("/session/new").body, get("/rooms/1", as: sign_in("ada")).body].join
    paths = pages.scan(%r{/assets/[^"?]+}).uniq
    assert_operator paths.length, :>, 60
    paths.each do |path|
      res = get(path)
      assert_equal "200", res.code, path
      assert_equal "public, max-age=31536000, immutable", res["cache-control"]
    end
  end

  def test_sends_content_types_browsers_accept
    manifest = JSON.parse(File.read("#{Server::ROOT}/public/assets/.manifest.json"))
    {"application.js" => "text/javascript", "base.css" => "text/css", "search.svg" => "image/svg+xml", "tada.mp3" => "audio/mpeg"}.each do |name, type|
      assert get("/assets/#{manifest.fetch(name)}")["content-type"].start_with?(type), name
    end
  end

  def test_serves_nothing_outside_the_assets
    %w[/assets/../../deps.env /assets/%2e%2e/%2e%2e/deps.env /assets/missing.js /assets/].each { |path| assert_equal "404", get(path).code, path }
  end

  def test_the_policy_allows_exactly_the_inline_scripts
    res = get("/session/new")
    policy = res["content-security-policy"]
    res.body.scan(%r{<script[^>]*>(.*?)</script>}m).flatten.each do |script|
      assert_includes policy, "'sha256-#{Digest::SHA256.base64digest(script)}'"
    end
    refute_match(/script-src[^;]*unsafe/, policy)
  end

  def test_service_worker_and_manifest
    assert_match(/javascript/, get("/service-worker.js")["content-type"])
    manifest = JSON.parse(get("/webmanifest").body)
    manifest["icons"].each { |icon| assert_equal "image/png", get(icon["src"])["content-type"] }
  end

  def test_avatars_need_a_signed_link
    ada = sign_in("ada")
    link = get("/rooms/1", as: ada).body[%r{/users/[^"/]+--\h+/avatar}]
    res = get(link, as: ada)
    assert_equal "image/svg+xml", res["content-type"]
    assert_includes res.body, ">A</text>"
    assert_equal "404", get(link.sub("--", "--0"), as: ada).code
    assert_equal "404", get("/users/1/avatar", as: ada).code
  end

  def test_avatars_open_from_rails_signed_ids
    ada = sign_in("ada")
    # Signed by Rails 8 for user 1 (Ada) with SECRET_KEY_BASE "s" * 64, as Rails' pages link avatars.
    rails = "eyJfcmFpbHMiOnsiZGF0YSI6MSwicHVyIjoidXNlci9hdmF0YXIifX0--1ffffbe5eb60a5dc275b43173094b10a5513390a65d6b45510bed9af4a237eb2"
    assert_includes get("/users/#{rails}/avatar", as: ada).body, ">A</text>"
    assert_equal "404", get("/users/#{rails.sub("--1", "--2")}/avatar", as: ada).code
  end
end
