source "https://rubygems.org"

# CRuby only. The native build uses the packages in spin.toml.
gem "nokogiri", "~> 1.19"
gem "bcrypt", "~> 3.1"
gem "ruby-vips", "~> 2.2"
gem "rqrcode", "~> 3.2"
gem "sqlite3", "~> 2.9"
gem "rack", "~> 3.2"

group :test do
  gem "minitest", "~> 5.27"
  gem "websocket-driver", "~> 0.8"
end

# bin/lint
group :lint do
  gem "rubocop", "~> 1.93", require: false
  gem "rubocop-performance", "~> 1.26", require: false
  gem "reek", "~> 6.5", require: false
  gem "flay", "~> 2.13", require: false
  gem "debride", "~> 1.13", require: false
end
