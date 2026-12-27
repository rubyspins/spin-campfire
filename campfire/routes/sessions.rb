require_relative "../app"
require_relative "../cable/live"
require_relative "../email"

module Campfire
  module SessionHelpers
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
      show page, Views.sessions_new(page: page, email: email, can_reset: Email.enabled?)
      halt
    end
  end

  class App < Road
    extend SessionHelpers

    get "/session/new" do
      redirect "/first_run" unless Store::Accounts.exists?

      page = new_page("Sign in")
      page.head = %(<meta name="turbo-visit-control" content="reload">)
      show page, Views.sessions_new(page: page, can_reset: Email.enabled?)
    end

    post "/session" do
      address = client_ip
      email = form["email_address"].to_s
      sign_in_refused 429, "Too many attempts. Try again in a few minutes.", email if Store::Users.too_many_attempts?(address)

      signed = Store::Users.authenticate(email, form["password"].to_s) || sign_in_refused(401, "Wrong email address or password.", email)
      Store::Users.forget_attempt(address)
      return_to = session.delete("return_to").to_s
      start_session signed.user_id, signed.digest
      redirect local_path?(return_to) ? return_to : "/", 302
    end

    delete "/session" do
      user_id = current_user_id
      endpoint = form["push_subscription_endpoint"].to_s
      Store[:push_subscriptions].where(user_id: user_id, endpoint: endpoint).delete unless endpoint.empty?
      Store::Users.end_session(session["token"].to_s)
      Cable::Live.sessions_ended(user_id)
      session.delete("token")
      redirect "/session/new", 303
    end
  end
end
