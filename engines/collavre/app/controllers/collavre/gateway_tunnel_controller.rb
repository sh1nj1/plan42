# frozen_string_literal: true

module Collavre
  # Collavre's side of the reverse tunnel. The proxy is the client: it
  # registers once, then long-polls for jobs and uploads their events. Contract:
  # cli-openai-proxy `docs/reverse-tunnel.md`.
  class GatewayTunnelController < ActionController::API
    include ActionController::HttpAuthentication::Token::ControllerMethods

    # A poll holds a Puma thread, so the hold is capped below the proxy's
    # 60 s maximum; the proxy simply polls again.
    MAX_WAIT_SECONDS = 25
    MAX_CAPACITY = 64
    POLL_INTERVAL = 0.5

    rate_limit to: 10, within: 1.minute, only: :register, with: -> { render_error("Too many requests", :too_many_requests) }

    before_action :authenticate_gateway!, except: :register

    def self.pause(seconds)
      sleep(seconds)
    end

    def register
      gateway, credential = AgentGateway.register_tunnel(
        params[:registration_token].to_s,
        name: params[:name],
        version: params[:version]
      )
      return render_error("Invalid or expired registration token", :unauthorized) unless gateway

      render json: { credential: credential, gateway_id: gateway.id }
    end

    def jobs
      jobs = wait_for_jobs(capacity, wait_seconds)
      return render_error("Invalid gateway credential", :unauthorized) if jobs.nil?
      return head :no_content if jobs.empty?

      render json: { jobs: jobs.map(&:payload) }
    end

    # Uploads count as liveness too: a proxy at full capacity stops polling
    # but keeps sending heartbeats and chunks.
    def events
      @gateway.touch_tunnel_seen!
      job = @gateway.tunnel_jobs.find_by(public_id: params[:id].to_s)
      return render_error("Unknown job", :not_found) unless job

      result = GatewayTunnel::EventBatch.new(job, events_param).apply
      return head :ok if result.status == :ok

      render_error(result.message, result.status)
    end

    # The proxy's keys, so an operator sets only COLLAVRE_URL and the
    # registration token. Fetched at proxy start; key changes apply on restart.
    def proxy_config
      @gateway.touch_tunnel_seen!
      response.headers["Cache-Control"] = "no-store"
      render json: @gateway.tunnel_proxy_config
    end

    private

    def authenticate_gateway!
      @gateway = authenticate_with_http_token do |token, _options|
        @credential = token
        AgentGateway.find_by_tunnel_credential(token)
      end
      render_error("Invalid gateway credential", :unauthorized) unless @gateway
    end

    # Polling the database keeps every web task interchangeable: a job queued
    # by any process is visible to whichever task holds the poll. Returns nil
    # once the credential is revoked mid-poll, so the proxy gets its 401 now.
    def wait_for_jobs(limit, wait)
      deadline = Time.current + wait
      loop do
        return unless credential_current?

        @gateway.touch_tunnel_seen!(name: request.headers["X-Gateway-Name"])
        jobs = GatewayTunnelJob.claim(@gateway, limit)
        return jobs if jobs.any? || Time.current >= deadline

        self.class.pause(POLL_INTERVAL)
      end
    end

    def credential_current?
      @gateway.reload
      @gateway.reverse? && @gateway.tunnel_credential_digest == AgentGateway.tunnel_digest(@credential)
    end

    def capacity
      params.fetch(:capacity, 1).to_i.clamp(1, MAX_CAPACITY)
    end

    def wait_seconds
      params.fetch(:wait, 0).to_i.clamp(0, MAX_WAIT_SECONDS)
    end

    def events_param
      request.request_parameters["events"]
    end

    def render_error(message, status)
      render json: { error: { message: message } }, status: status
    end
  end
end
