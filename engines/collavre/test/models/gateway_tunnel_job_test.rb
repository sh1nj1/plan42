require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class GatewayTunnelJobTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  setup do
    @gateway = create_reverse_gateway
    @now = Time.current
  end

  test "claims queued jobs atomically and hands out a wire payload" do
    job = create_tunnel_job(@gateway)

    claimed = Collavre::GatewayTunnelJob.claim(@gateway, 4, now: @now)

    assert_equal [ job ], claimed
    job.reload
    assert_predicate job, :leased?
    assert_equal 1, job.delivery_count
    assert_in_delta @now + Collavre::GatewayTunnel::LEASE, job.lease_expires_at, 1
    assert_match(/\A[A-Za-z0-9_-]{1,128}\z/, job.public_id)
    assert_equal(
      { id: job.public_id, method: "POST", path: "/v1/chat/completions",
        headers: { "Authorization" => "Bearer completion" }, body_base64: Base64.strict_encode64("{}") },
      job.payload
    )
    assert_empty Collavre::GatewayTunnelJob.claim(@gateway, 4, now: @now), "a live lease is not handed out twice"
  end

  test "a job that lost its lease before any event is redelivered, up to the limit" do
    job = create_tunnel_job(@gateway)
    Collavre::GatewayTunnelJob.claim(@gateway, 1, now: @now)

    later = @now + Collavre::GatewayTunnel::LEASE + 1.second
    job.update_columns(caller_seen_at: later)
    assert_equal [ job ], Collavre::GatewayTunnelJob.claim(@gateway, 1, now: later)
    assert_equal 2, job.reload.delivery_count

    job.update_columns(delivery_count: Collavre::GatewayTunnel::MAX_DELIVERIES, lease_expires_at: @now)
    assert_empty Collavre::GatewayTunnelJob.claim(@gateway, 1, now: later)
  end

  test "a job that produced an event is never redelivered" do
    job = create_tunnel_job(@gateway, state: :leased, next_seq: 1, lease_expires_at: @now - 1.minute)

    assert_empty Collavre::GatewayTunnelJob.claim(@gateway, 1, now: @now)
    assert_predicate job.reload, :leased?
  end

  test "a claim lost to another process is skipped" do
    job = create_tunnel_job(@gateway)
    relation = Collavre::GatewayTunnelJob.where(id: job.id)

    Collavre::GatewayTunnelJob.stub(:where, ->(*args) { args.first == { id: [] } ? relation.none : relation.where(state: :running) }) do
      assert_empty Collavre::GatewayTunnelJob.claim(@gateway, 1, now: @now)
    end
  end

  test "payload tolerates a job queued without headers" do
    job = create_tunnel_job(@gateway, request_headers: nil)

    assert_equal({}, job.payload[:headers])
  end

  test "an undelivered job expires sooner when no proxy is connected" do
    job = create_tunnel_job(@gateway, created_at: @now)

    assert_nil job.expiry_reason(@now + Collavre::GatewayTunnel::NOT_CONNECTED_TIMEOUT + 1.second)
    assert_equal "Gateway did not accept the request",
                 job.expiry_reason(@now + Collavre::GatewayTunnel::PICKUP_TIMEOUT + 1.second)

    @gateway.update_columns(tunnel_last_seen_at: 1.hour.ago)
    assert_nil job.reload.expiry_reason(@now + 1.second)
    assert_equal "Reverse tunnel gateway is not connected",
                 job.expiry_reason(@now + Collavre::GatewayTunnel::NOT_CONNECTED_TIMEOUT + 1.second)
  end

  test "a leased job expires once its lease lapses and nobody takes it again" do
    job = create_tunnel_job(@gateway, state: :leased, delivery_count: 1, lease_expires_at: @now)

    assert_nil job.expiry_reason(@now - 1.second)
    assert_nil job.expiry_reason(@now + 1.second)
    assert_equal "Gateway did not accept the request",
                 job.expiry_reason(@now + Collavre::GatewayTunnel::PICKUP_TIMEOUT + 1.second)

    job.delivery_count = Collavre::GatewayTunnel::MAX_DELIVERIES
    assert_equal "Gateway lost the request", job.expiry_reason(@now + 1.second)
  end

  test "a running job fails after the liveness window without events or heartbeats" do
    # The caller keeps polling, so only the proxy's silence can expire the job.
    caller_seen_at = @now + Collavre::GatewayTunnel::LIVENESS
    job = create_tunnel_job(@gateway, state: :running, last_event_at: @now, caller_seen_at: caller_seen_at)

    assert_nil job.expiry_reason(@now + Collavre::GatewayTunnel::LIVENESS - 1.second)
    assert_equal "Gateway stopped responding", job.expiry_reason(@now + Collavre::GatewayTunnel::LIVENESS + 1.second)
    assert_nil create_tunnel_job(@gateway, state: :completed).expiry_reason(@now)
  end

  test "the liveness window outlasts a heartbeat, a lost upload attempt and a server stall" do
    timing = Collavre::GatewayTunnel.proxy_timing
    gap = Collavre::GatewayTunnel::HEARTBEAT_INTERVAL + Collavre::GatewayTunnel::UPLOAD_ATTEMPT_TIMEOUT

    assert_operator Collavre::GatewayTunnel::LIVENESS, :>, gap + 15.seconds
    assert_equal Collavre::GatewayTunnel::LIVENESS.in_milliseconds, timing[:liveness_ms]
    assert_equal Collavre::GatewayTunnel::HEARTBEAT_INTERVAL.in_milliseconds, timing[:heartbeat_ms]
  end

  test "settling a job only works once" do
    job = create_tunnel_job(@gateway)

    assert job.fail!("x" * 300)
    assert_not job.cancel!
    job.reload
    assert_predicate job, :failed?
    assert_predicate job, :finished?
    assert_equal 255, job.error_message.length
  end

  test "a job whose caller lease lapsed is never handed out" do
    job = create_tunnel_job(@gateway, caller_seen_at: @now - Collavre::GatewayTunnel::CALLER_TIMEOUT - 1.second)

    assert_empty Collavre::GatewayTunnelJob.claim(@gateway, 1, now: @now)
    job.update_columns(caller_seen_at: @now)
    assert_equal [ job ], Collavre::GatewayTunnelJob.claim(@gateway, 1, now: @now)
  end

  test "a stale gateway snapshot cannot claim after its credential is revoked or the gateway deactivated" do
    job = create_tunnel_job(@gateway)
    stale = Collavre::AgentGateway.find(@gateway.id)

    @gateway.update_columns(active: false)
    assert_empty Collavre::GatewayTunnelJob.claim(stale, 1, now: @now)
    @gateway.update_columns(active: true, tunnel_credential_digest: "rotated")
    assert_empty Collavre::GatewayTunnelJob.claim(stale, 1, now: @now)
    assert_predicate job.reload, :queued?
  end

  test "a job whose caller stopped renewing expires even while the proxy is live" do
    job = create_tunnel_job(@gateway, state: :running, last_event_at: @now, caller_seen_at: @now)
    later = @now + Collavre::GatewayTunnel::CALLER_TIMEOUT + 1.second
    job.last_event_at = later

    assert_nil job.expiry_reason(@now + 1.second)
    assert_equal "Caller stopped waiting", job.expiry_reason(later)
  end

  test "the caller lease is renewed at most every few seconds" do
    job = create_tunnel_job(@gateway, caller_seen_at: @now)

    job.touch_caller!(@now + 1.second)
    assert_equal @now.to_i, job.reload.caller_seen_at.to_i

    job.touch_caller!(@now + 10.seconds)
    assert_equal (@now + 10.seconds).to_i, job.caller_seen_at.to_i
    assert_not job.changed?
    assert_equal (@now + 10.seconds).to_i, job.reload.caller_seen_at.to_i
  end

  test "expiry is rechecked under the row lock before failing" do
    job = create_tunnel_job(@gateway, state: :running, last_event_at: @now)
    later = @now + Collavre::GatewayTunnel::LIVENESS + 1.second
    assert job.expiry_reason(later), "the stale snapshot looks expired"

    Collavre::GatewayTunnelJob.where(id: job.id).update_all(last_event_at: later, caller_seen_at: later)

    assert_nil job.fail_if_expired!(later)
    assert_predicate job.reload, :running?
    assert_equal "Gateway stopped responding", job.fail_if_expired!(later + Collavre::GatewayTunnel::LIVENESS + 1.second)
    assert_predicate job.reload, :failed?
  end
end
