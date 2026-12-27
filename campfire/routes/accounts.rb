require "json"
require_relative "../app"
require_relative "../media"
require_relative "../store/files"

module Campfire
  module AccountHelpers
    def save_avatar(user_id) = save_picture("user[avatar]", "User", user_id, "avatar")

    def save_picture(field, record_type, record_id, name)
      file = upload(field) or return false

      staged = Store.files.stage(file)
      if SpinStorage::Media.image_type?(staged.content_type)
        Store.files.replace_attachment(record_type, record_id, name, staged, SpinStorage::Media.analyze(staged.path, staged.content_type))
        return true
      end
      Store.files.discard(staged)
      false
    end

    def person_name = stripped(form["user[name]"].to_s)
    def person_email = stripped(form["user[email_address]"].to_s)
    def stripped(value) = value.valid_encoding? ? value.strip : value

    def person_valid?(name, email, password)
      name.valid_encoding? && email.valid_encoding? && password.valid_encoding? && !name.empty? && name.length <= 100 &&
        email.match?(/\A[^\s@]+@[^\s@]+\z/) && !password.empty? && password.bytesize <= 72
    end

    def finish_signup(user_id)
      save_avatar user_id
      start_session user_id
      redirect "/", 303
    end

    def show_signup(title, content, nav = "")
      page = new_page(title)
      page.body_class = "signup"
      page.nav = nav unless nav.empty?
      show page, content
    end

    def show_join = show_signup("Sign up", Views.users_new(account: Store::Accounts.current), Views.users_new_nav)
  end

  class App < Road
    extend AccountHelpers

    MAX_AVATAR_BODY = 10 * 1024 * 1024

    get "/first_run" do
      redirect "/" if Store::Accounts.exists?

      show_signup("Set up Campfire", Views.first_runs_show)
    end

    post "/first_run", max_body: MAX_AVATAR_BODY do
      redirect "/" if Store::Accounts.exists?

      name = person_name
      email = person_email
      password = form["user[password]"].to_s
      unless person_valid?(name, email, password)
        status 422
        show_signup("Set up Campfire", Views.first_runs_show)
        halt
      end
      user_id = Store::Accounts.set_up(name, email, Store::Users.digest(password))
      user_id.zero? ? redirect("/") : finish_signup(user_id)
    end

    get "/join/:code" do |code|
      not_found! unless Store::Accounts.join_code?(code)
      show_join
    end

    post "/join/:code", max_body: MAX_AVATAR_BODY do |code|
      not_found! unless Store::Accounts.join_code?(code)
      name = person_name
      email = person_email
      password = form["user[password]"].to_s
      unless person_valid?(name, email, password)
        status 422
        show_join
        halt
      end
      user_id = Store::Users.join(name, email, Store::Users.digest(password))
      if user_id.zero?
        status 409
        show_join
        halt
      end
      finish_signup(user_id)
    end
  end
end
