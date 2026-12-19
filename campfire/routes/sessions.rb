# frozen_string_literal: true

require_relative "../app"
require_relative "../cable/live"

module Campfire
  module SessionHelpers
    # Signs user_id in, ending the session this browser had. digest: the one a sign-in checked.
    # When they can't sign in any more, the browser goes to the sign-in page.
    def start_session(user_id, digest = "")
      before = current_user_id
      Store::Users.end_session(session["token"].to_s)
      Cable::Live.sessions_ended(before) if before > 0
      token = Store::Users.start_session(user_id, client_ip, header("user-agent").to_s, digest)
      session["token"] = token
      redirect "/session/new", 303 if token.empty?
    end

    def sign_in_refused(code, alert, email)
      status code
      page = new_page("Sign in")
      page.alert = alert
      show page, Views.sessions_new(page: page, email: email)
      halt
    end
  end

  class App < Road
    extend SessionHelpers

    get "/session/new" do
      redirect "/first_run" unless Store::Accounts.exists?
      page = new_page("Sign in")
      page.head = %(<meta name="turbo-visit-control" content="reload">)
      show page, Views.sessions_new(page: page)
    end

    # Rails allows ten attempts per address in three minutes. Here only failures count, so
    # people signing in from one office don't lock each other out.
    post "/session" do
      address = client_ip
      email = form["email_address"].to_s
      sign_in_refused 429, "Too many attempts. Try again in a few minutes.", email if Store::Users.too_many_attempts?(address)
      signed = Store::Users.authenticate(email, form["password"].to_s)
      sign_in_refused 401, "Wrong email address or password.", email if signed.nil?
      Store::Users.forget_attempt(address)
      return_to = session.delete("return_to").to_s
      start_session signed.user_id, signed.digest
      # 302 like Rails' redirect_to, which clients of the Rails app expect after signing in.
      redirect local_path?(return_to) ? return_to : "/", 302
    end

    delete "/session" do
      user_id = current_user_id
      # Rails' SessionsController: the browser signing out names its push subscription.
      endpoint = form["push_subscription_endpoint"].to_s
      Store[:push_subscriptions].where(user_id: user_id, endpoint: endpoint).delete unless endpoint.empty?
      Store::Users.end_session(session["token"].to_s)
      Cable::Live.sessions_ended(user_id)
      session.delete("token")
      redirect "/session/new", 303
    end
  end
end
