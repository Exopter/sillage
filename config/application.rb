require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
require "action_view/railtie"
require "action_cable/engine"
require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Sillage
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Tunnel videos go to the object storage bucket when one is configured, else the default service.
    config.x.tunnel_video_storage_service = ENV["OBJECT_STORAGE_BUCKET"].present? ? :tunnel_videos : nil
    # Browsers send flight videos straight to the bucket when one is configured.
    config.x.flight_video_direct_service = ENV["OBJECT_STORAGE_BUCKET"].present? ? :flight_videos : nil
    # Signed firmware images go to the object storage bucket when one is configured, else the default service.
    config.x.firmware_release_storage_service = ENV["OBJECT_STORAGE_BUCKET"].present? ? :firmware_releases : nil
    # Serve attachments only through authenticated, record-authorized downloads.
    config.active_storage.draw_routes = false
    config.active_storage.content_types_allowed_inline += %w[video/mp4]

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")
    config.i18n.available_locales = [ :en ]
    config.i18n.default_locale = :en
  end
end
