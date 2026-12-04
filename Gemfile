source "https://rubygems.org"

ruby "3.3.11"

gem "rack", "~> 3.2"
gem "puma", "~> 7.2"
# The shared Prism Bot message lifecycle engine; its native extension builds with Rust and libclang.
gem "aiaiaiai-prism-bot-core",
  git: "https://github.com/aiaiaiai-org/prism-bot",
  ref: "baef9a2a974bd7e2f11f5b3a601a41669d65f81e",
  glob: "gems/prism-bot-core/*.gemspec"

group :development, :test do
  gem "minitest", "~> 5.25"
  gem "rake", "~> 13.2"
end
