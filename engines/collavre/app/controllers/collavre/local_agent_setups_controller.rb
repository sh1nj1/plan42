# frozen_string_literal: true

module Collavre
  # Builds a prompt the user pastes into their own coding agent so it installs
  # cli-openai-proxy, connects it to a reverse gateway and makes it start at
  # boot. The onboarding step completes when the proxy registers.
  class LocalAgentSetupsController < ApplicationController
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 ::1].freeze

    def show; end

    # The token is shown once, like the gateway registration token page.
    def prompt
      @agent_gateway = setup_gateway
      @registration_token = @agent_gateway.issue_tunnel_registration_token!
      @collavre_url = request.base_url
      @instance_id = instance_id
      @allow_insecure = request.scheme == "http" && LOOPBACK_HOSTS.exclude?(request.host)
      response.headers["Cache-Control"] = "no-store"
      render :show
    end

    private

    # Names this Collavre's proxy service, credential file and port choice so a
    # computer can run one proxy per Collavre instance without them colliding.
    def instance_id
      [ request.host, request.optional_port ].compact.join("-").downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")
    end

    # Reuses an active reverse gateway no proxy has registered with yet, so
    # asking for the prompt again does not pile up unused gateways. Disabled
    # gateways are skipped: the agent registration step only offers active ones.
    def setup_gateway
      gateways = Current.user.owned_agent_gateways
      gateways.active.reverse_tunnel.where(tunnel_credential_digest: nil).order(:id).last ||
        gateways.create!(name: unused_gateway_name(gateways), connection_mode: :reverse)
    end

    def unused_gateway_name(gateways)
      base = t("collavre.local_agent_setups.gateway_name")
      taken = gateways.pluck(:name)
      return base if taken.exclude?(base)

      "#{base} #{(2..).find { |n| taken.exclude?("#{base} #{n}") }}"
    end
  end
end
