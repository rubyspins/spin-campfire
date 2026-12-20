require "json"
require_relative "../app"
require_relative "../media"
require_relative "../store/files"

module Campfire
  module AccountHelpers
    def save_avatar(user_id) = save_picture("user[avatar]", "User", user_id, "avatar")

    # Keeps the picture sent with the form and returns whether there was one. Anything but an
    # image is ignored.
    def save_picture(field, record_type, record_id, name)
      file = upload(field)
      return false if file.nil?

      staged = Store::Files.stage(file)
      if Media.image_type?(staged.content_type)
        Store::Files.replace_attachment(record_type, record_id, name, staged, Media.analyze(staged.path, staged.content_type))
        return true
      end

      Store::Files.discard(staged)
      false
    end

    def person_name = stripped(form["user[name]"].to_s)
    def person_email = stripped(form["user[email_address]"].to_s)

    # Invalid UTF-8 is left as it is, for person_valid? to refuse.
    def stripped(value) = value.valid_encoding? ? value.strip : value

    # Rails' User model: a name, an email address, and a password bcrypt can take whole.
    def person_valid?(name, email, password)
      name.valid_encoding? && email.valid_encoding? && password.valid_encoding? && !name.empty? && name.length <= 100 &&
        email.match?(/\A[^\s@]+@[^\s@]+\z/) && !password.empty? && password.bytesize <= 72
    end

    def join_refused(code)
      status code
      show_join
      halt
    end

    def show_first_run
      page = new_page("Set up Campfire")
      page.body_class = "signup"
      show page, Views.first_runs_show
    end

    def show_join
      page = new_page("Sign up")
      page.body_class = "signup"
      page.nav = Views.users_new_nav
      show page, Views.users_new(account: page.account)
    end
  end

  class App < Road
    extend AccountHelpers

    # Room for a photo from a phone, sent before anyone has signed in.
    MAX_AVATAR_BODY = 10 * 1024 * 1024

    get "/first_run" do
      redirect "/" if Store::Accounts.exists?

      show_first_run
    end

    post "/first_run", max_body: MAX_AVATAR_BODY do
      redirect "/" if Store::Accounts.exists?

      name = person_name
      email = person_email
      password = form["user[password]"].to_s
      unless person_valid?(name, email, password)
        status 422
        show_first_run
        halt
      end
      user_id = Store::Accounts.set_up(name, email, Store::Users.digest(password))
      redirect "/" if user_id.zero?

      save_avatar user_id
      start_session user_id
      redirect "/", 303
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
      join_refused 422 unless person_valid?(name, email, password)

      user_id = Store::Users.join(name, email, Store::Users.digest(password))
      join_refused 409 if user_id.zero?

      save_avatar user_id
      start_session user_id
      redirect "/", 303
    end
  end
end
