# frozen_string_literal: true

require "test_helper"

# Upstream Campfire's light and dark mode: a choice per browser, kept in the color_scheme cookie.
class ColorSchemeTest < CampfireTest
  def test_the_profile_offers_light_dark_and_the_device
    page = get("/users/me/profile", as: sign_in("ada")).body
    %w[light dark auto].each { |scheme| assert_includes page, %(value="#{scheme}") }
    assert_match(/value="auto" checked/, page)
    assert_includes page, %(<html data-controller="color-scheme")
    assert_includes page, %(content="#000000" media="(prefers-color-scheme: dark)" data-color-scheme="dark")
  end

  def test_a_picked_scheme_applies_before_any_script
    cookie = "#{sign_in("ada")}; color_scheme=dark"
    page = get("/rooms/#{LOBBY}", as: cookie).body
    assert_includes page, %(<html data-color-scheme="dark" data-controller="color-scheme")
    assert_includes page, %(content="#000000" media="all" data-color-scheme="dark")
    assert_includes page, %(content="#ffffff" media="not all" data-color-scheme="light")
    assert_match(/value="dark" checked/, get("/users/me/profile", as: cookie).body)
    refute_includes get("/rooms/#{LOBBY}", as: "#{sign_in("ada")}; color_scheme=%22%3E").body, "data-color-scheme=\"\""
  end
end
