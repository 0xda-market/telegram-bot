source "https://rubygems.org"

ruby "3.3.11"

gem "rack", "~> 3.2"
gem "puma", "~> 7.2"
# The shared Prism Bot message lifecycle engine; its native extension builds with Rust and libclang.
gem "aiaiaiai-prism-bot-core",
  git: "https://github.com/aiaiaiai-org/prism-bot",
  ref: "67e98e137b43502e8f6b88be29142f59f8f9e873",
  glob: "gems/prism-bot-core/*.gemspec"

group :development, :test do
  gem "minitest", "~> 5.25"
  gem "rake", "~> 13.2"
end
