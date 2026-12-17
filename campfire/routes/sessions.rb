# frozen_string_literal: true

require_relative "../app"

module Campfire
  class App < Road
    get "/session/new" do
      page "Sign in", Views.sessions_new(email: "", failed: false)
    end

    post "/session" do
      user_id = Store::Users.authenticate(form["email_address"].to_s, form["password"].to_s)
      if user_id.nil?
        status 401
        page "Sign in", Views.sessions_new(email: form["email_address"].to_s, failed: true)
      else
        session["token"] = Store::Users.start_session(user_id, ip.to_s, header("user-agent").to_s)
        redirect "/", 303
      end
    end

    delete "/session" do
      Store::Users.end_session(session["token"].to_s)
      session.delete("token")
      redirect "/session/new", 303
    end
  end
end
