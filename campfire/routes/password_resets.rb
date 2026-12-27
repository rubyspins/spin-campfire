require_relative "../app"
require_relative "../cable/live"
require_relative "../email"
require_relative "../jobs/mail"
require_relative "sessions"

module Campfire
  module PasswordResetHelpers
    ASKING = "/session/password_resets/new"

    def ensure_email_is_on
      not_found! unless Email.enabled?
    end

    # Goes back to asking for a link, with something to say there.
    def ask_for_link(kind, text)
      session[kind] = text
      redirect ASKING, 303
    end

    def limit_resets(key, count, seconds)
      ask_for_link("alert", "Too many requests. Try again in a few minutes.") if Store::Users.attempts("reset:#{key}", seconds) > count
    end

    def person_for_reset(token) = Store::Users.for_password_reset(token) || ask_for_link("alert", "That link has expired. Ask for a new one.")
  end

  class App < Road
    extend PasswordResetHelpers

    get "/session/password_resets/new" do
      ensure_email_is_on
      redirect "/first_run" unless Store::Accounts.exists?

      alert = session.delete("alert").to_s
      notice = session.delete("reset_notice").to_s
      page = new_page("Reset your password")
      show page, Views.sessions_password_resets_new(page: page, alert: alert, notice: notice)
    end

    # Answers the same whether or not the address belongs to someone.
    post "/session/password_resets" do
      ensure_email_is_on
      limit_resets client_ip, 10, 180
      email = form["email_address"].to_s
      # Also by address, so that nobody can flood one person's inbox from many places.
      limit_resets OpenSSL::Digest::SHA256.hexdigest(email.downcase), 3, 900
      user_id = Store::Users.resettable_id(email)
      Jobs::MailQueue.password_reset(user_id) if user_id > 0
      ask_for_link "reset_notice", "Check your email for a link to choose a new password."
    end

    get "/session/password_resets/:token" do |token|
      ensure_email_is_on
      person = person_for_reset(token)
      page = new_page("Choose a new password")
      show page, Views.sessions_password_resets_show(page: page, token: token, email: person.email)
    end

    patch "/session/password_resets/:token" do |token|
      ensure_email_is_on
      limit_resets client_ip, 10, 180
      password = form["password"].to_s
      person_for_reset(token)
      halt 422, {error: "password"} unless password.valid_encoding? && !password.empty? && password.bytesize <= 72

      signed = Store::Users.reset_password(token, password) || person_for_reset("")
      Cable::Live.sessions_ended(signed.user_id)
      start_session signed.user_id, signed.digest
      redirect "/", 303
    end
  end
end
