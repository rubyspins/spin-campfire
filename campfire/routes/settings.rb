# frozen_string_literal: true

require "json"
require_relative "../app"
require_relative "../cable/live"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/settings"
require_relative "accounts"
require_relative "users"

module Campfire
  module SettingsHelpers
    # The logo, the name and the room setting each come from a form of their own.
    def update_account
      administrator!
      values = form
      if values.key?("account[name]")
        name = stripped(values["account[name]"].to_s)
        halt 422, {error: "name"} unless name.valid_encoding? && !name.empty? && name.length <= 100
        Store::Settings.rename_account(name)
      end
      setting = values["account[settings][restrict_room_creation_to_administrators]"].to_s
      Store::Settings.restrict_room_creation(setting == "true" || setting == "1") unless setting.empty?
      save_logo
      redirect "/account/edit", 303
    end

    # Keeps the picture sent with the form. Anything but an image is ignored.
    def save_logo
      file = upload("account[logo]")
      return if file.nil?
      staged = Store::Files.stage(file)
      return Store::Files.discard(staged) unless Media.image_type?(staged.content_type)
      metadata = JSON.generate(Media.analyze(staged.path, staged.content_type))
      Store::Files.replace_attachment("Account", Store::Settings.account_id, "logo", staged, metadata)
      Store::Settings.touch_account
    end

    # The form sends "member", then "administrator" when the box is ticked.
    def change_role(id)
      administrator!
      person = Store::Users.find(id)
      not_found! if person.nil? || person.bot? || !person.active?
      role = form["user[role]"].to_s
      halt 422, {error: "role"} unless role == "member" || role == "administrator"
      done = Store::Settings.set_role(id, role == "administrator" ? Store::Settings::ADMINISTRATOR : Store::Settings::MEMBER)
      halt 422, {error: "last_administrator"} unless done
      redirect "/account/edit", 303
    end

    def update_custom_styles
      administrator!
      css = form["account[custom_styles]"].to_s
      halt 422, {error: "custom_styles"} unless css.valid_encoding? && css.bytesize <= App::MAX_CUSTOM_STYLES
      Store::Settings.save_custom_styles(css)
      redirect "/account/custom_styles/edit", 303
    end
  end

  class App < Road
    extend SettingsHelpers

    MAX_CUSTOM_STYLES = 100_000

    get("/account") { redirect "/account/edit" }

    # Everyone sees the account and its people. Only administrators change them.
    get "/account/edit" do
      page = new_page("Account settings")
      page.nav = Views.accounts_edit_nav(page: page)
      page.footer = Views.accounts_edit_footer
      include_banned = page.user.administrator?
      administrators = Store::Settings.administrators(include_banned)
      members = Store::Settings.members(include_banned, 1)
      next_page = members.length > Store::Settings::PAGE ? 2 : 0
      show page, Views.accounts_edit(page: page, administrators: administrators, members: members.first(Store::Settings::PAGE), next_page: next_page)
    end

    # The next page of members, for the frame at the end of the list.
    get "/account/users" do
      refuse_page_visit
      number = query["page"].to_s.to_i
      number = 1 if number < 1
      viewer = Store::Users.find(current_user_id)
      members = Store::Settings.members(viewer.administrator?, number)
      rows = +""
      members.first(Store::Settings::PAGE).each { |person| rows << Views.accounts_users_user(user: person, viewer: viewer) }
      rows << Views.accounts_users_next_page_container(number: number + 1) if members.length > Store::Settings::PAGE
      turbo_streams Views.turbo_stream("replace", "next_page_container", rows)
    end

    patch("/account", max_body: MAX_AVATAR_BODY) { update_account }
    put("/account", max_body: MAX_AVATAR_BODY) { update_account }

    delete "/account/logo" do
      administrator!
      Store::Settings.remove_attachment("Account", Store::Settings.account_id, "logo")
      Store::Settings.touch_account
      redirect "/account/edit", 303
    end

    post "/account/join_code" do
      administrator!
      Store::Settings.new_join_code
      redirect "/account/edit", 303
    end

    patch("/account/users/:id(int)") { |id| change_role(id) }
    put("/account/users/:id(int)") { |id| change_role(id) }

    delete "/account/users/:id(int)" do |id|
      administrator!
      person = Store::Users.find(id)
      not_found! if person.nil? || person.bot?
      halt 422, {error: "last_administrator"} unless Store::Settings.deactivate(id)
      Cable::Live.sessions_ended(id)
      redirect "/account/edit", 303
    end

    get "/account/custom_styles/edit" do
      administrator!
      page = new_page("Custom styles")
      page.back = "/account/edit"
      page.nav = Views.link_back(page.back)
      show page, Views.accounts_custom_styles_edit(account: page.account)
    end

    patch("/account/custom_styles", max_body: MAX_CUSTOM_STYLES * 2) { update_custom_styles }
    put("/account/custom_styles", max_body: MAX_CUSTOM_STYLES * 2) { update_custom_styles }

    get "/account/custom_styles.css" do
      content_type "text/css; charset=utf-8"
      res.body = Store::Accounts.current.custom_styles
      nil
    end
  end
end
