# frozen_string_literal: true

require_relative "../app"

module Campfire
  class App < Road
    get "/first_run" do
      redirect "/" if Store::Accounts.exists?
      show new_page("Set up Campfire"), Views.first_runs_show
    end

    post "/first_run" do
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
      start_session user_id
      redirect "/", 303
    end

    get "/join/:code" do |code|
      not_found! unless Store::Accounts.join_code?(code)
      page = new_page("Join")
      show page, Views.users_new(account: page.account)
    end

    post "/join/:code" do |code|
      not_found! unless Store::Accounts.join_code?(code)
      name = person_name
      email = person_email
      password = form["user[password]"].to_s
      join_refused 422 unless person_valid?(name, email, password)
      user_id = Store::Users.join(name, email, Store::Users.digest(password))
      join_refused 409 if user_id.zero?
      start_session user_id
      redirect "/", 303
    end

    def self.person_name = stripped(form["user[name]"].to_s)
    def self.person_email = stripped(form["user[email_address]"].to_s)

    # Invalid UTF-8 is left as it is, for person_valid? to refuse.
    def self.stripped(value) = value.valid_encoding? ? value.strip : value

    # Rails' User model: a name, an email address, and a password bcrypt can take whole.
    def self.person_valid?(name, email, password)
      name.valid_encoding? && email.valid_encoding? && password.valid_encoding? && !name.empty? && name.length <= 100 &&
        email.match?(/\A[^\s@]+@[^\s@]+\z/) && !password.empty? && password.bytesize <= 72
    end

    def self.join_refused(code)
      status code
      page = new_page("Join")
      show page, Views.users_new(account: page.account)
      halt
    end
  end
end
