# frozen_string_literal: true

module Collavre
  # Reverse-mode credentials for an agent gateway. Both secrets are stored only
  # as SHA-256 digests: they are random 256-bit values, so a slow KDF buys
  # nothing, and a leaked row must not let anyone poll for prompts.
  module AgentGatewayTunnel
    extend ActiveSupport::Concern

    REGISTRATION_TOKEN_TTL = 24.hours
    REGISTRATION_TOKEN_PREFIX = "cgr_"
    CREDENTIAL_PREFIX = "cgt_"
    TUNNEL_ATTRIBUTES = %i[
      tunnel_registration_token_digest tunnel_registration_token_expires_at tunnel_credential_digest
      tunnel_registered_at tunnel_last_seen_at tunnel_client_name tunnel_client_version
    ].freeze
    # Secrets a reverse gateway generates when left blank. The proxy fetches
    # them over the tunnel (GET /gateway_tunnel/config), so nobody copies them.
    GENERATED_SECRET_ATTRIBUTES = %i[admin_key completion_key identity_secret].freeze

    included do
      # No generated scopes: `reverse` would shadow Relation#reverse.
      enum :connection_mode, { direct: 0, reverse: 1 }, default: :direct, scopes: false
      scope :reverse_tunnel, -> { where(connection_mode: :reverse) }
      # Holds a live proxy credential. Revoking clears the credential but keeps
      # tunnel_registered_at, so that column alone does not mean connected.
      scope :tunnel_credentialed, -> { reverse_tunnel.where.not(tunnel_credential_digest: nil) }

      has_many :tunnel_jobs, class_name: "Collavre::GatewayTunnelJob", dependent: :delete_all

      before_validation :drop_base_url_in_reverse_mode
      before_validation :generate_blank_tunnel_secrets, if: :reverse?
      after_update :drop_tunnel_state_after_leaving_reverse_mode, if: -> { saved_change_to_connection_mode? && direct? }
    end

    class_methods do
      def tunnel_digest(token)
        Digest::SHA256.hexdigest(token.to_s)
      end

      def find_by_tunnel_credential(credential)
        return if credential.blank?

        reverse_tunnel.find_by(tunnel_credential_digest: tunnel_digest(credential))
      end

      # Exchanges a one-time registration token for a long-lived credential.
      # Returns [gateway, credential] or nil when the token is unknown, used or
      # expired. The row lock makes a replayed token lose a concurrent race.
      def register_tunnel(token, name:, version:)
        return if token.blank?

        gateway = reverse_tunnel.find_by(tunnel_registration_token_digest: tunnel_digest(token))
        registered = gateway&.with_lock { gateway.complete_tunnel_registration(token, name: name, version: version) }
        ActiveSupport::Notifications.instrument(OnboardingNotices::GATEWAY_CONNECTED, user: gateway.owner, gateway: gateway) if registered
        registered
      end
    end

    def issue_tunnel_registration_token!
      token = "#{REGISTRATION_TOKEN_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
      update_columns(
        tunnel_registration_token_digest: self.class.tunnel_digest(token),
        tunnel_registration_token_expires_at: REGISTRATION_TOKEN_TTL.from_now
      )
      token
    end

    # Disconnects the proxy (its next poll answers 401 and it deletes the stored
    # credential) and voids any unused registration token.
    def revoke_tunnel_credential!
      update_columns(
        tunnel_credential_digest: nil,
        tunnel_registration_token_digest: nil,
        tunnel_registration_token_expires_at: nil,
        tunnel_last_seen_at: nil,
        updated_at: Time.current
      )
      invalidate_health_after_configuration_change
      tunnel_jobs.unfinished.find_each { |job| job.fail!("Gateway credential was revoked") }
    end

    def tunnel_registered?
      tunnel_credential_digest.present?
    end

    def tunnel_registration_pending?
      tunnel_registration_token_digest.present? && tunnel_registration_token_expires_at&.future?
    end

    def tunnel_connected?(now = Time.current)
      reverse? && tunnel_registered? && tunnel_last_seen_at.present? &&
        tunnel_last_seen_at > now - GatewayTunnel::CONNECTED_WINDOW
    end

    # A poll is the heartbeat. Throttled so a proxy that polls back to back
    # does not write the row on every request.
    def touch_tunnel_seen!(name: nil, now: Time.current)
      renamed = name.present? && name.to_s.truncate(100) != tunnel_client_name
      return if !renamed && tunnel_last_seen_at.present? && tunnel_last_seen_at > now - 5.seconds

      attributes = { tunnel_last_seen_at: now }
      attributes[:tunnel_client_name] = name.to_s.truncate(100) if renamed
      update_columns(attributes)
    end

    # Call under the row lock; see .register_tunnel.
    def complete_tunnel_registration(token, name:, version:)
      return unless tunnel_registration_token_digest == self.class.tunnel_digest(token)
      return unless tunnel_registration_token_expires_at&.future?

      credential = "#{CREDENTIAL_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
      update_columns(
        tunnel_credential_digest: self.class.tunnel_digest(credential),
        tunnel_registration_token_digest: nil,
        tunnel_registration_token_expires_at: nil,
        tunnel_registered_at: Time.current,
        tunnel_last_seen_at: Time.current,
        tunnel_client_name: name.to_s.truncate(100).presence,
        tunnel_client_version: version.to_s.truncate(50).presence,
        # A new proxy must not inherit the old one's verdict, and advancing
        # updated_at voids any probe still running against the old credential.
        updated_at: Time.current
      )
      invalidate_health_after_configuration_change
      [ self, credential ]
    end

    # What a registered proxy needs to serve this gateway, delivered over the
    # authenticated tunnel instead of copied into the proxy's environment.
    def tunnel_proxy_config
      {
        admin_key: admin_key,
        completion_key: completion_key.presence,
        identity_secret: identity_secret.presence,
        workspace_mode: workspace_mode,
        provisioning: true,
        tunnel: GatewayTunnel.proxy_timing
      }
    end

    # A host no URL dials: `.invalid` never resolves, so a reverse gateway that
    # somehow reached an HTTP transport fails closed instead of leaking.
    def tunnel_origin
      "http://agent-gateway-#{id}.tunnel.invalid"
    end

    private

    def drop_base_url_in_reverse_mode
      self.base_url = nil if reverse?
    end

    # 32 random bytes encode to 43 characters, above MIN_IDENTITY_SECRET_BYTES.
    def generate_blank_tunnel_secrets
      GENERATED_SECRET_ATTRIBUTES.each do |attribute|
        public_send("#{attribute}=", SecureRandom.urlsafe_base64(32)) if public_send(attribute).blank?
      end
    end

    def drop_tunnel_state_after_leaving_reverse_mode
      update_columns(TUNNEL_ATTRIBUTES.index_with(nil))
    end
  end
end
