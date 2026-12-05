# frozen_string_literal: true

# Mountable engines own a separate route set whose `default_url_options` start
# empty. Their `*_url` helpers (e.g. `collavre.import_user_themes_url` in a
# view) take the route set's optimized generation path, which reads the host
# from the engine route set rather than the current request, and raise
# "Missing host to link to!" when it is blank.
#
# Point every engine route set at the application's `default_url_options`
# hash. The hash is shared, not copied, so later in-place host overrides (the
# DB-backed `default_url_host` in `config/initializers/integration_settings_app.rb`)
# reach the engines too.
module EngineUrlOptions
  def self.share!(app = Rails.application, engines: Rails::Engine.descendants)
    shared = app.routes.default_url_options
    engines.each do |engine|
      next if engine <= Rails::Application

      engine.routes.default_url_options = shared
    end
    shared
  end
end
