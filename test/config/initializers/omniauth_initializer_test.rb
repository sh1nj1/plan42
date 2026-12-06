# frozen_string_literal: true

require "test_helper"

class OmniauthInitializerTest < ActiveSupport::TestCase
  setup do
    Rails.cache.clear
    @original_test_mode = OmniAuth.config.test_mode
    @original_github_mock = OmniAuth.config.mock_auth[:github]
  end

  teardown do
    Rails.cache.clear
    OmniAuth.config.test_mode = @original_test_mode
    OmniAuth.config.mock_auth[:github] = @original_github_mock
  end

  test "OmniAuth middleware registers GitHub with credentials saved in admin integration settings" do
    Collavre::IntegrationSetting.create!(key: "github_client_id", value: "db-client-id", category: "github_oauth")
    Collavre::IntegrationSetting.create!(key: "github_client_secret", value: "db-client-secret", category: "github_oauth")

    github = find_strategy(build_omniauth_middleware, OmniAuth::Strategies::GitHub)

    assert github, "expected GitHub OmniAuth strategy to be registered"
    assert_equal "db-client-id", github.options.client_id
    assert_equal "db-client-secret", github.options.client_secret
  end

  test "OmniAuth middleware skips GitHub when no credentials and mock disabled" do
    with_env("GITHUB_CLIENT_ID" => nil, "GITHUB_CLIENT_SECRET" => nil, "GITHUB_MOCK" => "0") do
      Rails.application.credentials.stub(:dig, nil) do
        assert_nil find_strategy(build_omniauth_middleware, OmniAuth::Strategies::GitHub)
      end
    end
  end

  test "OmniAuth middleware registers mock GitHub provider when mock is enabled" do
    with_env("GITHUB_CLIENT_ID" => nil, "GITHUB_CLIENT_SECRET" => nil, "GITHUB_MOCK" => "1") do
      Rails.application.credentials.stub(:dig, nil) do
        github = find_strategy(build_omniauth_middleware, OmniAuth::Strategies::GitHub)

        assert_equal "mock-client-id", github.options.client_id
        assert OmniAuth.config.test_mode
        assert_equal "dev-user", OmniAuth.config.mock_auth[:github].info.nickname
      end
    end
  end

  test "OmniAuth middleware registers Google with credentials saved in admin integration settings" do
    Collavre::IntegrationSetting.create!(key: "google_client_id", value: "google-id", category: "google_oauth")
    Collavre::IntegrationSetting.create!(key: "google_client_secret", value: "google-secret", category: "google_oauth")

    google = find_strategy(build_omniauth_middleware, OmniAuth::Strategies::GoogleOauth2)

    assert_equal "google-id", google.options.client_id
  end

  test "resolve prefers DB value over ENV" do
    Collavre::IntegrationSetting.create!(key: "github_client_id", value: "from-db", category: "github_oauth")

    with_env("GITHUB_CLIENT_ID" => "from-env") do
      assert_equal "from-db", OmniauthSettings.resolve(:github_client_id, %i[github client_id])
    end
  end

  test "resolve falls back to ENV when the database is unavailable" do
    raise_db_error = ->(_key) { raise ActiveRecord::ConnectionNotEstablished }

    with_env("GITHUB_CLIENT_ID" => "from-env") do
      Collavre::IntegrationSettings::Resolver.stub(:get, raise_db_error) do
        assert_equal "from-env", OmniauthSettings.resolve(:github_client_id, %i[github client_id])
      end
    end
  end

  test "OmniAuth middleware uses ENV credentials when the core gem has no resolver" do
    settings = Collavre::IntegrationSettings
    resolver = settings::Resolver
    settings.send(:remove_const, :Resolver)

    with_env("GITHUB_CLIENT_ID" => "from-env", "GITHUB_CLIENT_SECRET" => "env-secret", "GITHUB_MOCK" => "0") do
      github = find_strategy(build_omniauth_middleware, OmniAuth::Strategies::GitHub)

      assert github, "expected GitHub OmniAuth strategy to be registered"
      assert_equal "from-env", github.options.client_id
      assert_equal "env-secret", github.options.client_secret
    end
  ensure
    settings.const_set(:Resolver, resolver) if resolver
  end

  test "resolve propagates NameError from inside the resolver" do
    raise_name_error = ->(_key) { raise NameError, "resolver failure" }

    Collavre::IntegrationSettings::Resolver.stub(:get, raise_name_error) do
      error = assert_raises(NameError) { OmniauthSettings.resolve(:github_client_id, %i[github client_id]) }
      assert_match "resolver failure", error.message
    end
  end

  test "resolve falls back to Rails credentials when no setting is present" do
    with_env("GITHUB_CLIENT_ID" => nil) do
      Rails.application.credentials.stub(:dig, "from-credentials") do
        assert_equal "from-credentials", OmniauthSettings.resolve(:github_client_id, %i[github client_id])
      end
    end
  end

  test "github_mock_enabled? honours explicit setting and defaults to development without client id" do
    assert OmniauthSettings.github_mock_enabled?("1", "client-id")
    assert_not OmniauthSettings.github_mock_enabled?("0", nil)
    assert_not OmniauthSettings.github_mock_enabled?(nil, nil)

    Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("development")) do
      assert OmniauthSettings.github_mock_enabled?(nil, nil)
      assert_not OmniauthSettings.github_mock_enabled?(nil, "client-id")
    end
  end

  private

  def build_omniauth_middleware
    middleware = Rails.application.config.middleware.find { |m| m.klass == OmniAuth::Builder }
    OmniAuth::Builder.new(->(_env) { [ 200, {}, [] ] }, &middleware.block).to_app
  end

  def find_strategy(app, strategy_class)
    while app
      return app if app.is_a?(strategy_class)

      app = app.instance_variable_get(:@app)
    end
    nil
  end

  def with_env(values)
    original = values.keys.index_with { |key| ENV[key] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    original.each { |key, value| ENV[key] = value }
  end
end
