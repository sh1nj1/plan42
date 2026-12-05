require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class GatewayTunnelSweepJobTest < ActiveJob::TestCase
  include GatewayTunnelTestHelper

  test "fails abandoned jobs and prunes old finished ones" do
    gateway = create_reverse_gateway
    now = Time.current
    abandoned = create_tunnel_job(gateway, state: :running, last_event_at: now - Collavre::GatewayTunnel::LIVENESS - 1.second)
    live = create_tunnel_job(gateway, state: :running, last_event_at: now)
    old = create_tunnel_job(gateway, state: :completed)
    old.chunks.create!(seq: 0, data: "x", created_at: now)
    old.update_columns(updated_at: now - 2.hours)
    recent = create_tunnel_job(gateway, state: :failed)

    Collavre::GatewayTunnelSweepJob.perform_now(now: now)

    assert_predicate abandoned.reload, :failed?
    assert_predicate live.reload, :running?
    assert_not Collavre::GatewayTunnelJob.exists?(old.id)
    assert_not Collavre::GatewayTunnelChunk.exists?(tunnel_job_id: old.id)
    assert Collavre::GatewayTunnelJob.exists?(recent.id)
  end

  test "fails a job whose caller died while the proxy kept streaming" do
    gateway = create_reverse_gateway
    now = Time.current
    job = create_tunnel_job(gateway, state: :running, last_event_at: now, caller_seen_at: now - 1.minute)

    Collavre::GatewayTunnelSweepJob.perform_now(now: now)

    assert_predicate job.reload, :failed?
    assert_equal "Caller stopped waiting", job.error_message
  end
end
