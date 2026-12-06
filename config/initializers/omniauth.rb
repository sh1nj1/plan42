# Register OAuth keys with the IntegrationSettings registry so the admin UI
# can surface them and `Collavre::IntegrationSettings::Resolver` can serve
# values via the DB > ENV > default precedence. Registered eagerly (not in
# `to_prepare`) because the middleware below resolves values at boot.
if defined?(Collavre::IntegrationSettings::Registry)
  registry = Collavre::IntegrationSettings::Registry.instance
  registry.register(:google_client_id,     category: "google_oauth", sensitive: false, requires_restart: true)
  registry.register(:google_client_secret, category: "google_oauth", sensitive: true,  requires_restart: true)
  registry.register(:github_client_id,     category: "github_oauth", sensitive: false, requires_restart: true)
  registry.register(:github_client_secret, category: "github_oauth", sensitive: true,  requires_restart: true)
end

require Rails.root.join("config/omniauth_settings").to_s

# The block below runs when Rails builds the middleware stack, after the
# autoloaders are set up, so credentials saved in the admin Integration
# Settings page (`Collavre::IntegrationSetting`) are resolved here.
Rails.application.config.middleware.use OmniAuth::Builder do
  settings = OmniauthSettings.load
  google_client_id = settings[:google_client_id]
  google_client_secret = settings[:google_client_secret]
  github_client_id = settings[:github_client_id]
  github_client_secret = settings[:github_client_secret]
  github_mock_enabled = settings[:github_mock_enabled]

  if google_client_id.present? && google_client_secret.present?
    provider :google_oauth2,
             google_client_id,
             google_client_secret,
             scope: %w[
               https://www.googleapis.com/auth/userinfo.email
               https://www.googleapis.com/auth/calendar.app.created
             ].join(" "),
             access_type: "offline",
             prompt: "consent",
             include_granted_scopes: "true"
  end

  if github_client_id.present? && github_client_secret.present?
    provider :github,
             github_client_id,
             github_client_secret,
             scope: "repo read:org admin:repo_hook",
             allow_signup: false
  elsif github_mock_enabled
    provider :github,
             "mock-client-id",
             "mock-client-secret",
             scope: "repo read:org admin:repo_hook",
             allow_signup: false
  end

  OmniauthSettings.enable_github_mock! if github_mock_enabled
end

OmniAuth.config.allowed_request_methods = %i[get post]
