require "spec_helper"
require_relative "support/mail_relay"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/tokens"
require_relative "../campfire/email"

# Rails Campfire's password reset by email, against an app of its own that has email set up.
module PasswordResetsHelpers
  ASKING = "/session/password_resets/new"

  class << self
    attr_accessor :app, :relay
  end

  def app = PasswordResetsHelpers.app
  def relay = PasswordResetsHelpers.relay

  def start_with_email
    PasswordResetsHelpers.relay = MailRelay.new
    PasswordResetsHelpers.app = Server::Fresh.new("DISABLE_SSL" => "true", "SMTP_ADDRESS" => "127.0.0.1", "SMTP_PORT" => relay.port.to_s, "SMTP_TLS" => "none",
      "MAILER_FROM_ADDRESS" => "Campfire <campfire@chat.example.com>", "BASE_URL" => "https://chat.example.com/")
    app.db[:accounts].insert(name: "Tea & Co", join_code: "x", created_at: Server::NOW, updated_at: Server::NOW)
    app.start
  end

  def ask_app(method, path, form: nil, as: nil, address: "203.0.113.#{rand(1..250)}", **headers)
    req = Net::HTTP.const_get(method).new(path)
    req["x-forwarded-for"] = address
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    req.set_form_data(form) if form
    res = Net::HTTP.start("127.0.0.1", app.port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    expect(res.code).not_to(eq("500"), app.log.lines.last(5).join)
    res
  end

  def cookie_of(res) = res["set-cookie"].to_s.split(";").first

  def member(name, **values)
    digest = BCrypt::Password.create(Server::PASSWORD, cost: 5).to_s
    app.db[:users].insert({ name:, email_address: "#{name.split.first.downcase}@example.test", password_digest: digest, role: 0, status: 0,
      created_at: Server::NOW, updated_at: Server::NOW }.merge(values))
  end

  def token_for(id, expires_at = Time.now.to_i + 900)
    digest = app.db[:users].where(id:).get(:password_digest)
    Campfire::Tokens.generate("#{id}.#{Campfire::Tokens.password_tail(digest)}", "password_reset", expires_at)
  end

  def signs_in?(email, password) = ask_app(:Post, "/session", form: { email_address: email, password: }).code == "302"

  # What the page says after a redirect to it.
  def said(res)
    expect([res.code, res["location"]]).to eq(["303", ASKING])
    ask_app(:Get, ASKING, as: cookie_of(res)).body[%r{<p class="margin-none">([^<]*)</p>}, 1]
  end

  # The parts of a message, decoded.
  def parts(message) = message[:body].scan(/base64\r\n\r\n(.*?)\r\n--/m).map { |part| part[0].unpack1("m").force_encoding(Encoding::UTF_8) }
end

include PasswordResetsHelpers

start_with_email
SpinSpec.after_suite do
  app.stop
  relay.stop
end

describe "Password resets" do
  it "lets someone choose a new password from the emailed link, once" do
    name = "ann#{SecureRandom.hex(3)}"
    id = member("#{name} <b>Lee")
    old = cookie_of(ask_app(:Post, "/session", form: { email_address: "#{name}@example.test", password: Server::PASSWORD }))
    expect(ask_app(:Get, "/session/new").body).to include(ASKING)

    asked = ask_app(:Post, "/session/password_resets", form: { email_address: "#{name}@example.test" }, host: "evil.example", x_forwarded_host: "evil.example")
    expect(said(asked)).to eq("Check your email for a link to choose a new password.")
    message = relay.message
    expect(message[:to]).to eq("#{name}@example.test")
    expect(message[:body]).to include("From: Campfire <campfire@chat.example.com>\r\n", "Subject: Reset your password\r\n")
    expect(message[:body]).not_to include("evil.example")
    text, html = parts(message)
    link = text[%r{https://chat\.example\.com(/session/password_resets/\S+)}, 1]
    expect(text).to start_with("Hi #{name},")
    expect(html).to include("Tea &amp; Co", "https://chat.example.com#{link}")
    expect(html).not_to include("evil.example")

    expect(ask_app(:Get, link).body).to include("Choose a new password", "#{name}@example.test")
    changed = ask_app(:Patch, link, form: { password: "a new password" })
    expect([changed.code, changed["location"]]).to eq(%w[303 /])
    expect(app.db[:sessions].where(user_id: id).count).to eq(1)
    expect(ask_app(:Get, "/users/me/profile", as: cookie_of(changed)).code).to eq("200")
    expect(ask_app(:Get, "/users/me/profile", as: old).code).to eq("302")
    expect(signs_in?("#{name}@example.test", "a new password")).to be(true)

    expect(said(ask_app(:Patch, link, form: { password: "another password" }))).to eq("That link has expired. Ask for a new one.")
    expect(signs_in?("#{name}@example.test", "a new password")).to be(true)
  end

  it "refuses links that expired, were made up, or are for something else" do
    id = member("Bo#{SecureRandom.hex(3)}")
    digest = app.db[:users].where(id:).get(:password_digest)
    transfer = Campfire::Tokens.generate("#{id}.#{Campfire::Tokens.password_tail(digest)}", "transfer", Time.now.to_i + 900)
    [token_for(id, Time.now.to_i - 1), "not-a-token", transfer, Campfire::Tokens.generate("#{id}.", "password_reset", Time.now.to_i + 900)].each do |token|
      path = "/session/password_resets/#{token}"
      expect(said(ask_app(:Get, path))).to eq("That link has expired. Ask for a new one.")
      expect(said(ask_app(:Patch, path, form: { password: "a new password" }))).to eq("That link has expired. Ask for a new one.")
    end
    expect(app.db[:users].where(id:).get(:password_digest)).to eq(digest)
  end

  it "refuses an empty or too long password" do
    id = member("Cy#{SecureRandom.hex(3)}")
    ["", "x" * 73].each { |password| expect(ask_app(:Patch, "/session/password_resets/#{token_for(id)}", form: { password: }).code).to eq("422") }
  end

  it "answers the same for an unknown address, and sends bots, banned and deactivated people nothing" do
    before = app.db[:spin_jobs].count
    tail = SecureRandom.hex(3)
    ids = [member("bot#{tail}", role: 2), member("banned#{tail}", status: 2), member("gone#{tail}", status: 1)]
    %w[bot banned gone nobody].each do |name|
      expect(said(ask_app(:Post, "/session/password_resets", form: { email_address: "#{name}#{tail}@example.test" }))).to eq("Check your email for a link to choose a new password.")
    end
    expect(app.db[:spin_jobs].count).to eq(before)
    ids.each { |id| expect(ask_app(:Get, "/session/password_resets/#{token_for(id)}").code).to eq("303") }
  end

  it "limits requests by where they come from and by the address asked for" do
    from = "198.51.100.#{rand(1..250)}"
    answers = Array.new(11) { |i| said(ask_app(:Post, "/session/password_resets", form: { email_address: "n#{i}@example.test" }, address: from)) }
    expect(answers.tally.values).to eq([10, 1])
    expect(answers.last).to eq("Too many requests. Try again in a few minutes.")

    email = "flood#{SecureRandom.hex(3)}@example.test"
    answers = Array.new(4) { |i| said(ask_app(:Post, "/session/password_resets", form: { email_address: i.odd? ? email.upcase : email }, address: "192.0.2.#{i + 1}")) }
    expect(answers.last).to eq("Too many requests. Try again in a few minutes.")
    expect(app.db[:campfire_sign_in_attempts].select_map(:ip_address).join).not_to include("flood")
  end

  it "keeps the address and the link out of the job, and tries again when the server is busy" do
    name = "dee#{SecureRandom.hex(3)}"
    id = member(name)
    relay.answer = "451 busy"
    ask_app(:Post, "/session/password_resets", form: { email_address: "#{name}@example.test" })
    job = nil
    100.times do
      job = app.db[:spin_jobs].where(payload: "password_reset:#{id}").first
      break if job && job["attempts"].to_i > 0 && job.to_s.include?("451")

      sleep 0.05
    end
    expect(job.to_s).to include("451 busy")
    expect(job.to_s).not_to include("@example.test")
    relay.answer = "250 taken"
    expect(relay.message(30)[:to]).to eq("#{name}@example.test")
  end

  it "is off without email" do
    expect(get("/session/new").body).not_to include("Forgot your password?")
    expect(get(ASKING).code).to eq("404")
    expect(post("/session/password_resets", { email_address: "ada@example.test" }).code).to eq("404")
    expect(get("/session/password_resets/x").code).to eq("404")
    expect(patch("/session/password_resets/x", { password: "a new password" }).code).to eq("404")
  end

  it "says why email is off" do
    ready = { "SMTP_ADDRESS" => "smtp.example.com", "MAILER_FROM_ADDRESS" => "a@example.com", "TLS_DOMAIN" => "chat.example.com, other.example.com" }
    before = ENV.to_h
    problem = lambda do |changes|
      ENV.update(ready.merge(changes))
      Campfire::Email.problem
    ensure
      ENV.replace(before)
    end
    expect(problem.call({})).to eq("")
    { { "SMTP_ENABLED" => "false" } => "SMTP_ENABLED", { "SMTP_ADDRESS" => " " } => "SMTP_ADDRESS", { "MAILER_FROM_ADDRESS" => "" } => "MAILER_FROM_ADDRESS isn't set",
     { "MAILER_FROM_ADDRESS" => "nobody" } => "isn't an email address", { "TLS_DOMAIN" => "" } => "BASE_URL (or TLS_DOMAIN)", { "BASE_URL" => "chat.example.com" } => "full address",
     { "BASE_URL" => "https://chat.example.com/path" } => "full address", { "SMTP_SSL_VERIFY_MODE" => "none" } => "valid certificate",
     { "SMTP_AUTHENTICATION" => "login" } => "plain", { "SMTP_TLS" => "none", "SMTP_USERNAME" => "me" } => "needs TLS" }.each do |changes, reason|
      expect(problem.call(changes)).to include(reason)
    end
  end
end
