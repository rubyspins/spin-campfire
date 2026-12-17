# frozen_string_literal: true

require_relative "../app"

module Campfire
  class App < Road
    get "/session/new" do
      page = new_page("Sign in")
      page.head = %(<meta name="turbo-visit-control" content="reload">)
      show page, Views.sessions_new(page: page)
    end

    post "/session" do
      user_id = Store::Users.authenticate(form["email_address"].to_s, form["password"].to_s)
      if user_id.nil?
        status 401
        page = new_page("Sign in")
        page.alert = "Wrong email address or password."
        show page, Views.sessions_new(page: page, email: form["email_address"].to_s)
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
