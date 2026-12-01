# frozen_string_literal: true

module Collavre
  # Fails tunnel jobs whose caller or proxy went away without settling them
  # (a live caller applies the same expiry rules while it waits), and prunes finished
  # jobs so request headers and bodies do not outlive their use.
  class GatewayTunnelSweepJob < ApplicationJob
    RETENTION = 1.hour

    queue_as :default
    limits_concurrency to: 1, key: -> { "sweep" }, duration: 1.hour, on_conflict: :discard

    def perform(now: Time.current)
      GatewayTunnelJob.unfinished.includes(:agent_gateway).find_each do |job|
        job.fail_if_expired!(now) if job.expiry_reason(now)
      end
      GatewayTunnelJob.where.not(state: GatewayTunnelJob::UNFINISHED_STATES)
                      .where(updated_at: ...(now - RETENTION))
                      .in_batches(of: 500) { |batch| batch.delete_all }
    end
  end
end
