source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.3"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Use JavaScript with ESM import maps [https://github.com/rails/importmap-rails]
gem "importmap-rails"
# Hotwire's SPA-like page accelerator [https://turbo.hotwired.dev]
gem "turbo-rails"
# Hotwire's modest JavaScript framework [https://stimulus.hotwired.dev]
gem "stimulus-rails"

# Database PostgreSQL
gem "pg", "~> 1.6"
# Filtri di ricerca sull'elenco dei post
gem "ransack", "~> 4.4"

# Accesso all'app con email e password [https://github.com/heartcombo/devise]
gem "devise", "~> 5.0"
# Permessi: chi può vedere e fare cosa [https://github.com/CanCanCommunity/cancancan]
gem "cancancan", "~> 3.6"

# Esportazione e importazione dei post in un archivio zip [https://github.com/rubyzip/rubyzip]
gem "rubyzip", "~> 3.4", require: "zip"

# Deposito temporaneo dei video per Instagram su Cloudflare R2 (compatibile S3) [https://github.com/aws/aws-sdk-ruby]
gem "aws-sdk-s3", "~> 1.172", require: false

# Miniature delle immagini allegate (Active Storage, con ImageMagick)
gem "image_processing", "~> 1.14"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
# gem "bcrypt", "~> 3.1.7"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"
end
