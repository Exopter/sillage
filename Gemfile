source "https://rubygems.org"

gem "rails", "~> 8.1.3", ">= 8.1.4.1"
gem "propshaft"
# Use PostgreSQL as the single database for application and Solid adapters.
gem "pg", "~> 1.7"
gem "puma", ">= 8.0.5"
gem "importmap-rails"
gem "turbo-rails"
gem "stimulus-rails"
# Parse FlySight CSV logs on Ruby versions where csv is no longer bundled by default.
gem "csv"

# Read FlySight session archives uploaded as ZIP files.
gem "rubyzip", ">= 2.4", "< 4"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
gem "bcrypt", "~> 3.1"

# Send transactional email through Postmark.
gem "postmark-rails"

# ActivityKit pushes use HTTP/2 and Apple provider tokens.
gem "httpx"
gem "jwt"

# Generate and verify authenticator-app TOTP codes.
gem "rotp"
gem "rqrcode"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Use the database-backed adapters for Rails.cache, Active Job, and Action Cable
gem "solid_cache"
gem "solid_queue"
gem "solid_cable"

# S3-compatible object storage for tunnel videos.
gem "aws-sdk-s3", require: false

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

gem "kamal", require: false

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  gem "rubocop-rails-omakase", require: false
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console"
end

# Keep the multipart parser on the patched release line.
gem "rack", ">= 3.2.8", "< 3.3"

# Security floors for the HTML advisories published on 2026-11-02.
gem "nokogiri", ">= 1.19.6", "< 2.0"
gem "rails-html-sanitizer", ">= 1.7.2", "< 2.0"
