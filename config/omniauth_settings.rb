# frozen_string_literal: true

# Resolves OmniAuth provider credentials with DB > ENV > credentials precedence.
#
# Must be called after the Zeitwerk autoloaders are set up (i.e. when Rails
# builds the middleware stack), not while `config/initializers` run: during
# initializers `Collavre::IntegrationSetting` cannot be autoloaded, so values
# saved through the admin Integration Settings page would be silently ignored.
module OmniauthSettings
  DATABASE_ERRORS = [
    ActiveRecord::StatementInvalid,
    ActiveRecord::NoDatabaseError,
    ActiveRecord::ConnectionNotEstablished,
    ActiveRecord::Encryption::Errors::Base
  ].freeze

  module_function

  # @return [Hash{Symbol => String, Boolean, nil}]
  def load
    github_client_id = resolve(:github_client_id, %i[github client_id])

    {
      google_client_id: resolve(:google_client_id, %i[google client_id]),
      google_client_secret: resolve(:google_client_secret, %i[google client_secret]),
      github_client_id: github_client_id,
      github_client_secret: resolve(:github_client_secret, %i[github client_secret]),
      github_mock_enabled: github_mock_enabled?(resolve(:github_mock, %i[github mock]), github_client_id)
    }
  end

  def resolve(key, credentials_path)
    setting_value(key).presence || Rails.application.credentials.dig(*credentials_path)
  end

  def setting_value(key)
    # Older installed core gems may not provide the resolver.
    return ENV[key.to_s.upcase] unless defined?(Collavre::IntegrationSettings::Resolver)

    Collavre::IntegrationSettings::Resolver.get(key)
  rescue *DATABASE_ERRORS
    # DB not ready (e.g. asset precompile during image build) — fall back to ENV.
    ENV[key.to_s.upcase]
  end

  def github_mock_enabled?(mock_setting, github_client_id)
    return mock_setting == "1" if mock_setting.present?

    Rails.env.development? && github_client_id.blank?
  end

  # Development fallback when no real GitHub credentials are configured.
  # Set GITHUB_MOCK=0 to explicitly disable.
  def enable_github_mock!
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:github] = OmniAuth::AuthHash.new(
      provider: "github",
      uid: "12345",
      info: { nickname: "dev-user", name: "Dev User", image: "https://avatars.githubusercontent.com/u/12345" },
      credentials: { token: "fake-dev-token" }
    )
  end
end
