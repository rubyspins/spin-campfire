# frozen_string_literal: true

require_relative "../app"

module Campfire
  class App < Road
    get "/session/new" do
      redirect "/first_run" unless Store::Accounts.exists?
      page = new_page("Sign in")
      page.head = %(<meta name="turbo-visit-control" content="reload">)
      show page, Views.sessions_new(page: page)
    end

    # Rails allows ten attempts per address in three minutes. Here only failures count, so
    # people signing in from one office don't lock each other out.
    post "/session" do
      address = ip.to_s
      email = form["email_address"].to_s
      sign_in_refused 429, "Too many attempts. Try again in a few minutes.", email if Store::Users.too_many_attempts?(address)
      user_id = Store::Users.authenticate(email, form["password"].to_s)
      sign_in_refused 401, "Wrong email address or password.", email if user_id.nil?
      Store::Users.forget_attempt(address)
      return_to = session.delete("return_to").to_s
      start_session user_id
      redirect local_path?(return_to) ? return_to : "/", 303
    end

    delete "/session" do
      Store::Users.end_session(session["token"].to_s)
      session.delete("token")
      redirect "/session/new", 303
    end

    # Signs user_id in, ending the session this browser had.
    def self.start_session(user_id)
      Store::Users.end_session(session["token"].to_s)
      session["token"] = Store::Users.start_session(user_id, ip.to_s, header("user-agent").to_s)
    end

    def self.sign_in_refused(code, alert, email)
      status code
      page = new_page("Sign in")
      page.alert = alert
      show page, Views.sessions_new(page: page, email: email)
      halt
    end
  end
end
