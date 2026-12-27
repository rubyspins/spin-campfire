require "securerandom"
require "spin_jobs"
require_relative "../email"
require_relative "../store/accounts"
require_relative "../store/users"
require_relative "../views"

module Campfire
  module Jobs
    # Emails. A job holds the person's id; their address and the link are read when it runs.
    module MailQueue
      extend self

      HANDLER = "mail"
      ATTEMPTS = 5

      def password_reset(user_id)
        SpinJobs::Queue.new(Store.db).enqueue("mail-#{SecureRandom.uuid}", HANDLER, "password_reset:#{user_id}", max_attempts: ATTEMPTS)
      end
    end

    class MailDelivery
      def perform(job)
        kind, id = job.payload.split(":")
        person = Store::Users.resettable(id.to_i)
        return if person.nil? || !Email.enabled?
        raise SpinJobs::Permanent, "unknown email" unless kind == "password_reset"

        url = "#{Email::BASE_URL}/session/password_resets/#{person.password_reset_token}"
        Email.deliver(person.email, "Reset your password", text(person, url),
          Views.mailers_password_reset(account: Store::Accounts.current, user: person, base_url: Email::BASE_URL, url: url))
      rescue SpinMail::PermanentError => e
        raise SpinJobs::Permanent, e.message
      end

      def text(person, url)
        <<~TEXT
          Hi #{person.first_name},

          Can't remember your password? No worries! Just click the link below to choose a new one.

          #{url}

          This link will work for 15 minutes. If you didn't ask for this, you can ignore this email and your password stays the same.
        TEXT
      end
    end
  end
end
