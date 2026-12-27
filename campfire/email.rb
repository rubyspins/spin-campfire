require "spin_mail"

module Campfire
  # Email, on when SMTP_ADDRESS, MAILER_FROM_ADDRESS and BASE_URL (or TLS_DOMAIN) are set, as in Rails Campfire.
  # A blank value counts as unset. Links use the configured address, never the request's, which anyone can set.
  module Email
    extend self

    def value(name) = ENV[name].to_s.strip

    def configured_url
      url = value("BASE_URL").delete_suffix("/")
      return url unless url.empty?

      domain = value("TLS_DOMAIN").split(",").first.to_s.strip
      domain.empty? ? "" : "https://#{domain}"
    end

    # Why email is off, or "" when it is on.
    def problem
      return "SMTP_ENABLED is false" if value("SMTP_ENABLED") == "false"
      return "SMTP_ADDRESS isn't set" if value("SMTP_ADDRESS").empty?
      return "MAILER_FROM_ADDRESS isn't set" if value("MAILER_FROM_ADDRESS").empty?
      return "BASE_URL (or TLS_DOMAIN) isn't set" if configured_url.empty?
      return "BASE_URL isn't a full address like https://chat.example.com" unless configured_url.match?(%r{\Ahttps?://[A-Za-z0-9.:\[\]-]+\z})

      unsupported
    end

    def unsupported
      SpinMail::Address.parse(value("MAILER_FROM_ADDRESS"))
      return "SMTP_SSL_VERIFY_MODE=none isn't supported: the server needs a valid certificate" if value("SMTP_SSL_VERIFY_MODE") == "none"
      return "SMTP_AUTHENTICATION can only be plain" unless ["", "plain"].include?(value("SMTP_AUTHENTICATION"))
      return "SMTP_USERNAME needs TLS" if value("SMTP_TLS") == "none" && !value("SMTP_USERNAME").empty?

      ""
    rescue SpinMail::InvalidAddress
      "MAILER_FROM_ADDRESS isn't an email address"
    end

    # A job may take 30 seconds in all.
    def relay
      port = value("SMTP_PORT").to_i
      domain = value("SMTP_DOMAIN")
      SpinMail::SMTP.new(host: value("SMTP_ADDRESS"), port: port.zero? ? 587 : port, user: value("SMTP_USERNAME"),
        password: value("SMTP_PASSWORD"), security: security, helo: domain.empty? ? "localhost" : domain, open_timeout: 5, read_timeout: 5)
    end

    def security
      case value("SMTP_TLS")
      when "true" then :tls
      when "none" then :none
      else :starttls
      end
    end

    PROBLEM = problem
    BASE_URL = configured_url

    def enabled? = PROBLEM.empty?
    def status = enabled? ? "Email is on, sending through #{value("SMTP_ADDRESS")}" : "Email is off because #{PROBLEM}"

    def deliver(to, subject, text, html)
      relay.deliver(SpinMail::Message.new(from: value("MAILER_FROM_ADDRESS"), to: to, subject: subject, text: text, html: html))
    end
  end
end
