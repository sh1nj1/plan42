# frozen_string_literal: true

require "test_helper"

class EngineUrlOptionsTest < ActiveSupport::TestCase
  # Engine `*_url` helpers read the host from the engine route set, which is
  # empty unless shared from the app. Without it `/user_themes` raised
  # "Missing host to link to!" in production when rendering the share link.

  FakeRoutes = Struct.new(:default_url_options)

  def fake_engine(routes = FakeRoutes.new({}))
    # Plain class (not a Rails::Engine subclass) to avoid registering a railtie.
    Class.new.tap { |klass| klass.define_singleton_method(:routes) { routes } }
  end

  def fake_app(options)
    Struct.new(:routes).new(FakeRoutes.new(options))
  end

  test "shares the application default_url_options hash with engine route sets" do
    app = fake_app({ host: "collavre.com", protocol: "https" })
    engine = fake_engine

    shared = EngineUrlOptions.share!(app, engines: [ engine ])

    assert_same app.routes.default_url_options, shared
    assert_same shared, engine.routes.default_url_options
  end

  test "propagates later in-place host overrides to engines" do
    app = fake_app({ host: "collavre.com" })
    engine = fake_engine

    EngineUrlOptions.share!(app, engines: [ engine ])
    app.routes.default_url_options[:host] = "custom.example"

    assert_equal "custom.example", engine.routes.default_url_options[:host]
  end

  test "skips application classes" do
    app = fake_app({ host: "collavre.com" })
    application_routes = Rails.application.routes
    original = application_routes.default_url_options

    EngineUrlOptions.share!(app, engines: [ Rails.application.class ])

    assert_same original, application_routes.default_url_options
  end

  test "lets a real engine route set build absolute urls" do
    routes = Collavre::Engine.routes
    original = routes.default_url_options
    app = fake_app({ host: "collavre.com", protocol: "https" })

    EngineUrlOptions.share!(app, engines: [ Collavre::Engine ])

    assert_equal "https://collavre.com/user_themes/import/abc",
                 routes.url_helpers.import_user_themes_url(token: "abc")
  ensure
    routes.default_url_options = original
  end
end
