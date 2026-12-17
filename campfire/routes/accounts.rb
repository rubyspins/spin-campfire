# frozen_string_literal: true

require "json"
require_relative "../app"
require_relative "../media"
require_relative "../store/files"

module Campfire
  module AccountHelpers
    # Keeps the picture sent with the form. Anything but an image is ignored.
    def save_avatar(user_id)
      file = upload("user[avatar]")
      return if file.nil?
      staged = Store::Files.stage(file)
      return Store::Files.discard(staged) unless Media.image_type?(staged.content_type)
      metadata = JSON.generate(Media.analyze(staged.path, staged.content_type))
      Store::Files.replace_attachment("User", user_id, "avatar", staged, metadata)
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
      page = new_page("Join")
      show page, Views.users_new(account: page.account)
      halt
    end
  end

  class App < Road
    extend AccountHelpers

    # Room for a photo from a phone, sent before anyone has signed in.
    MAX_AVATAR_BODY = 10 * 1024 * 1024

    get "/first_run" do
      redirect "/" if Store::Accounts.exists?
      show new_page("Set up Campfire"), Views.first_runs_show
    end

    post "/first_run", max_body: MAX_AVATAR_BODY do
      redirect "/" if Store::Accounts.exists?
      name = person_name
      email = person_email
      password = form["user[password]"].to_s
      unless person_valid?(name, email, password)
        status 422
        show new_page("Set up Campfire"), Views.first_runs_show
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
      page = new_page("Join")
      show page, Views.users_new(account: page.account)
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
