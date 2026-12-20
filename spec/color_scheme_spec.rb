require "spec_helper"

# Upstream Campfire's light and dark mode: a choice per browser, kept in the color_scheme cookie.
describe "Color scheme" do
  it "offers light, dark and the device's on the profile" do
    page = get("/users/me/profile", as: sign_in("ada")).body
    %w[light dark auto].each { |scheme| expect(page).to include(%(value="#{scheme}")) }
    expect(page).to match(/value="auto" checked/)
    expect(page).to include(%(<html data-controller="color-scheme"))
    expect(page).to include(%(content="#000000" media="(prefers-color-scheme: dark)" data-color-scheme="dark"))
  end

  it "applies the picked scheme before any script runs" do
    cookie = "#{sign_in("ada")}; color_scheme=dark"
    page = get("/rooms/#{LOBBY}", as: cookie).body
    expect(page).to include(%(<html data-color-scheme="dark" data-controller="color-scheme"))
    expect(page).to include(%(content="#000000" media="all" data-color-scheme="dark"))
    expect(page).to include(%(content="#ffffff" media="not all" data-color-scheme="light"))
    expect(get("/users/me/profile", as: cookie).body).to match(/value="dark" checked/)
    expect(get("/rooms/#{LOBBY}", as: "#{sign_in("ada")}; color_scheme=%22%3E").body).not_to include("data-color-scheme=\"\"")
  end
end
