# frozen_string_literal: true

module CollavreGithub
  # Resets a lent OAuth token once its lease (plus grace) has run out, so a
  # copy left on a local machine stops working. GitHub's "reset a token" API
  # invalidates the old token and returns a new one for the same grant; the
  # user does nothing.
  #
  # A 404 means GitHub no longer knows the token (the user revoked the app, or
  # secret scanning revoked it). The account is then marked as needing a
  # reconnect instead of being retried.
  class TokenRotation
    REQUEST_TIMEOUT = 10

    def self.call(account, now: Time.current)
      new(account, now).call
    end

    def self.revoke_retired(account, now: Time.current)
      new(account, now).revoke_retired
    end

    def initialize(account, now)
      @account = account
      @now = now
    end

    # Returns :rotated, :revoked or :skipped.
    def call
      @account.with_lock do
        next :skipped unless @account.rotation_due?(@now)

        rotate!
      end
    end

    # Resets the token now. The caller must hold the account's row lock.
    # Returns :rotated or :revoked; other GitHub failures raise.
    def rotate!
      new_token = app_client.reset_token(@account.token)[:token]
      @account.update!(token: new_token, token_leased_until: nil, token_lent_at: nil, token_rotated_at: @now)
      :rotated
    rescue Octokit::NotFound
      @account.update!(token_leased_until: nil, token_lent_at: nil, token_revoked_at: @now)
      :revoked
    end

    # Revokes the retired tokens (Account#assign_fresh_token) whose lease has
    # run out. A token GitHub no longer knows (404) counts as revoked; on any
    # other failure the token stays for the next run. Returns how many remain.
    def revoke_retired
      @account.with_lock do
        remaining = Array(@account.retired_tokens).reject { |entry| revoke_due?(entry) }
        @account.assign_retired_tokens(remaining)
        @account.save!
        remaining.size
      end
    end

    private

    def revoke_due?(entry)
      return false if Time.zone.parse(entry["revoke_after"]) > @now

      # Octokit returns false for a 404 (the token is already gone); either way
      # the token no longer works.
      app_client.delete_app_token(entry["token"])
      true
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("[CollavreGithub::TokenRotation] account=#{@account.id} retired token revoke failed: #{e.class}")
      false
    end

    def app_client
      options = { client_id: setting(:github_client_id), client_secret: setting(:github_client_secret),
                  connection_options: { request: { timeout: REQUEST_TIMEOUT, open_timeout: REQUEST_TIMEOUT } } }
      endpoint = setting(:github_api_endpoint)
      options[:api_endpoint] = endpoint if endpoint
      Octokit::Client.new(options)
    end

    # Same sources as the OmniAuth provider: settings (DB > ENV), then credentials.
    def setting(key)
      Collavre::IntegrationSettings::Resolver.get(key).presence ||
        Rails.application.credentials.dig(:github, key.to_s.delete_prefix("github_").to_sym).presence
    end
  end
end
