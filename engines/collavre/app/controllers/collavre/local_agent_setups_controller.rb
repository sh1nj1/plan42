# frozen_string_literal: true

module Collavre
  # Builds a prompt the user pastes into their own coding agent so it installs
  # cli-openai-proxy, connects it to a reverse gateway and makes it start at
  # boot. The onboarding step completes when the proxy registers.
  class LocalAgentSetupsController < ApplicationController
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 ::1].freeze

    def show
      @reconnectable_gateways = reconnectable_gateways
    end

    # The token is shown once, like the gateway registration token page.
    def prompt
      @agent_gateway = params[:agent_gateway_id].present? ? reconnectable_gateways.find(params[:agent_gateway_id]) : setup_gateway
      @registration_token = @agent_gateway.issue_tunnel_registration_token!
      @collavre_url = request.base_url
      @instance_id = instance_id
      @allow_insecure = request.scheme == "http" && LOOPBACK_HOSTS.exclude?(request.host)
      response.headers["Cache-Control"] = "no-store"
      render :show
    end

    private

    # Names the proxy service and credential file after this Collavre and the
    # gateway. A new gateway never replaces the service of a gateway that agents
    # already use; reconnecting a gateway replaces its own service.
    def instance_id
      host = [ request.host, request.optional_port ].compact.join("-").downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")
      "#{host}-gw#{@agent_gateway.id}"
    end

    # Connected gateways the user can point a reinstalled proxy back at, so its
    # agents keep their gateway.
    def reconnectable_gateways
      Current.user.owned_agent_gateways.active.reverse_tunnel.where.not(tunnel_credential_digest: nil).order(:name)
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
