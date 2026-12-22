source "https://rubygems.org"

# For CRuby. Native builds take their packages from spin.toml.

# Pinned to the same commits in spin.lock: bin/lint compares them.
group :spin do
  gem "spin-jobs", github: "rubyspins/spin-jobs", branch: "experiment/postgres"
  gem "spin-memo", github: "rubyspins/spin-memo"
  gem "spin-off", github: "rubyspins/spinoff", branch: "docs/datasets-over-raw-sql"
  gem "spin-road", github: "rubyspins/spin-road"
  gem "spin-storage", github: "rubyspins/spin-storage"
  gem "spin-unfurl", github: "rubyspins/spin-unfurl"
  gem "spin-webpush", github: "rubyspins/spin-webpush"
end

gem "bcrypt", "~> 3.1"
gem "nokogiri", "~> 1.19"
gem "pg", "~> 1.5"
gem "rack", "~> 3.2"
gem "rqrcode", "~> 3.2"
gem "ruby-vips", "~> 2.2"

group :test do
  gem "spin-spec", github: "rubyspins/spin-spec"
  gem "websocket-driver", "~> 0.8"
end

# bin/lint
group :lint do
  gem "debride", "~> 1.13", require: false
  gem "flay", "~> 2.13", require: false
  gem "reek", "~> 6.5", require: false
  gem "rubocop", "~> 1.93", require: false
  gem "rubocop-performance", "~> 1.26", require: false
end
