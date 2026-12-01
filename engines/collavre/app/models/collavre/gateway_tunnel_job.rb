# frozen_string_literal: true

module Collavre
  # One proxied HTTP request travelling through a reverse tunnel. Every state
  # change is a conditional UPDATE so web tasks and the caller can race on the
  # same row without in-process coordination.
  class GatewayTunnelJob < ApplicationRecord
    self.table_name = "agent_gateway_tunnel_jobs"

    UNFINISHED_STATES = %w[queued leased running].freeze

    belongs_to :agent_gateway, class_name: "Collavre::AgentGateway"
    has_many :chunks, class_name: "Collavre::GatewayTunnelChunk", foreign_key: :tunnel_job_id,
                      inverse_of: :tunnel_job, dependent: :delete_all

    enum :state, { queued: 0, leased: 1, running: 2, completed: 3, failed: 4, cancelled: 5 }

    # Carries the proxy completion key and the prompt.
    encrypts :request_headers, :request_body

    before_validation do
      self.public_id ||= SecureRandom.urlsafe_base64(24)
      self.caller_seen_at ||= Time.current
    end

    scope :unfinished, -> { where(state: UNFINISHED_STATES) }
    # A lease that lapsed before any event is the only redelivery allowed: a job
    # that produced output may have had side effects and must not run twice.
    # Nobody is waiting on a job whose caller lease lapsed, so it is never
    # started (the sweep fails it).
    scope :claimable, ->(now) do
      where(state: :queued)
        .or(where(state: :leased, next_seq: 0, lease_expires_at: ...now))
        .where(delivery_count: ...GatewayTunnel::MAX_DELIVERIES)
        .where(caller_seen_at: (now - GatewayTunnel::CALLER_TIMEOUT)..)
    end

    # The gateway subquery is part of the same UPDATE, so a credential revoked
    # (or a gateway deactivated) while a long poll waits cannot claim work with
    # the poll's stale authentication.
    def self.claim(gateway, limit, now: Time.current)
      authorized = AgentGateway.reverse_tunnel.where(
        id: gateway.id, active: true, tunnel_credential_digest: gateway.tunnel_credential_digest
      ).select(:id)
      ids = gateway.tunnel_jobs.claimable(now).order(:id).limit(limit).pluck(:id)
      claimed = ids.select do |id|
        where(id: id, agent_gateway_id: authorized).claimable(now).update_all(
          [ "state = ?, lease_expires_at = ?, last_event_at = ?, delivery_count = delivery_count + 1, updated_at = ?",
            states.fetch("leased"), now + GatewayTunnel::LEASE, now, now ]
        ) == 1
      end
      where(id: claimed).order(:id).to_a
    end

    def payload
      {
        id: public_id,
        method: http_method,
        path: path,
        headers: JSON.parse(request_headers.presence || "{}"),
        body_base64: request_body.to_s
      }
    end

    def finished?
      !UNFINISHED_STATES.include?(state)
    end

    # Why this job can no longer succeed, or nil while it still can.
    def expiry_reason(now = Time.current)
      proxy_expiry(now) || ("Caller stopped waiting" if caller_seen_at < now - GatewayTunnel::CALLER_TIMEOUT)
    end

    # Expiry is re-read under the row lock event uploads take, so a heartbeat
    # or re-claim that lands after a stale read cannot be overridden.
    def fail_if_expired!(now = Time.current)
      with_lock do
        reason = expiry_reason(now)
        fail!(reason) if reason
        reason
      end
    end

    # The caller writes this while it waits; throttled because it polls fast.
    def touch_caller!(now = Time.current)
      return if caller_seen_at > now - GatewayTunnel::CALLER_TOUCH_INTERVAL

      self.class.where(id: id).update_all(caller_seen_at: now)
      self.caller_seen_at = now
      clear_attribute_changes([ :caller_seen_at ])
    end

    def fail!(message)
      finish!(:failed, error_message: message.to_s.truncate(255))
    end

    def cancel!
      finish!(:cancelled)
    end

    private

    def proxy_expiry(now)
      case state
      when "queued" then pickup_expiry(created_at, now)
      when "leased" then lease_expiry(now)
      when "running" then "Gateway stopped responding" if last_event_at < now - GatewayTunnel::LIVENESS
      end
    end

    def finish!(state, **attributes)
      self.class.where(id: id, state: UNFINISHED_STATES)
          .update_all(state: self.class.states.fetch(state.to_s), updated_at: Time.current, **attributes) == 1
    end

    def lease_expiry(now)
      return if lease_expires_at > now
      return "Gateway lost the request" if delivery_count >= GatewayTunnel::MAX_DELIVERIES

      pickup_expiry(lease_expires_at, now)
    end

    def pickup_expiry(since, now)
      if agent_gateway.tunnel_connected?(now)
        "Gateway did not accept the request" if since < now - GatewayTunnel::PICKUP_TIMEOUT
      elsif since < now - GatewayTunnel::NOT_CONNECTED_TIMEOUT
        "Reverse tunnel gateway is not connected"
      end
    end
  end
end
