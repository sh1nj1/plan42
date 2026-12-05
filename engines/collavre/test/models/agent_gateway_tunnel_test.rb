require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class AgentGatewayTunnelTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  test "reverse gateways need no URL and drop one if given" do
    gateway = create_reverse_gateway(connected: false, base_url: "https://ignored.example.com")

    assert_predicate gateway, :reverse?
    assert_nil gateway.base_url
    assert_equal "http://agent-gateway-#{gateway.id}.tunnel.invalid/v1", gateway.completion_base_url
    assert_equal "http://agent-gateway-#{gateway.id}.tunnel.invalid/health", gateway.proxy_path("/health")
  end

  test "reverse gateways generate the keys the owner left blank" do
    gateway = Collavre::AgentGateway.create!(
      owner: users(:two), name: "Generated", connection_mode: :reverse, admin_key: "", completion_key: ""
    )

    keys = gateway.reload.slice(:admin_key, :completion_key, :identity_secret).values
    assert keys.all?(&:present?)
    assert_equal keys.uniq, keys
    assert_operator gateway.identity_secret.bytesize, :>=, Collavre::AgentGateway::MIN_IDENTITY_SECRET_BYTES
  end

  test "reverse gateways keep the keys the owner typed" do
    gateway = create_reverse_gateway(connected: false, identity_secret: "i" * 32)

    assert_equal [ "admin", "completion", "i" * 32 ], [ gateway.admin_key, gateway.completion_key, gateway.identity_secret ]
  end

  test "a cleared key on a reverse gateway is regenerated" do
    gateway = create_reverse_gateway(connected: false)

    gateway.update!(completion_key: nil)

    assert_predicate gateway.reload.completion_key, :present?
    assert_not_equal "completion", gateway.completion_key
  end

  test "direct gateways generate nothing" do
    gateway = Collavre::AgentGateway.new(owner: users(:two), name: "Direct", base_url: "https://proxy.example.com")

    assert_not gateway.valid?
    assert gateway.errors.added?(:admin_key, :blank)
    assert_nil gateway.completion_key
    assert_nil gateway.identity_secret
  end

  test "the proxy config carries the gateway's keys and routing" do
    gateway = create_reverse_gateway(connected: false, identity_secret: "i" * 32, workspace_mode: :per_user)

    assert_equal(
      { admin_key: "admin", completion_key: "completion", identity_secret: "i" * 32, workspace_mode: "per_user",
        provisioning: true, tunnel: { heartbeat_ms: 10_000, liveness_ms: 60_000 } },
      gateway.tunnel_proxy_config
    )
  end

  test "direct gateways still require a URL" do
    gateway = Collavre::AgentGateway.new(owner: users(:two), name: "x", admin_key: "a")

    assert_not gateway.valid?
    assert gateway.errors.added?(:base_url, :blank)
  end

  test "desktop-managed gateways cannot use the tunnel" do
    gateway = Collavre::AgentGateway.new(
      owner: users(:one), name: "desk", admin_key: "a", desktop_managed: true, connection_mode: :reverse
    )

    assert_not gateway.valid?
    assert gateway.errors.added?(:connection_mode, :desktop_direct_only)
  end

  test "a registration token is exchanged once for a credential stored as a digest" do
    gateway = create_reverse_gateway(connected: false)
    token = gateway.issue_tunnel_registration_token!

    assert_predicate gateway.reload, :tunnel_registration_pending?
    assert_not_includes gateway.attributes.values.compact.map(&:to_s), token

    registered, credential = Collavre::AgentGateway.register_tunnel(token, name: "office-1", version: "0.1.0")

    assert_equal gateway, registered
    assert credential.start_with?("cgt_")
    gateway.reload
    assert_predicate gateway, :tunnel_registered?
    assert_not gateway.tunnel_registration_pending?
    assert_equal [ "office-1", "0.1.0" ], [ gateway.tunnel_client_name, gateway.tunnel_client_version ]
    assert_equal gateway, Collavre::AgentGateway.find_by_tunnel_credential(credential)
    assert_nil Collavre::AgentGateway.register_tunnel(token, name: "again", version: nil), "token is single use"
  end

  test "unknown, blank and expired tokens do not register" do
    gateway = create_reverse_gateway(connected: false)
    token = gateway.issue_tunnel_registration_token!

    assert_nil Collavre::AgentGateway.register_tunnel("", name: nil, version: nil)
    assert_nil Collavre::AgentGateway.register_tunnel("cgr_unknown", name: nil, version: nil)
    travel Collavre::AgentGatewayTunnel::REGISTRATION_TOKEN_TTL + 1.second do
      assert_nil Collavre::AgentGateway.register_tunnel(token, name: nil, version: nil)
    end
    assert_nil Collavre::AgentGateway.find_by_tunnel_credential("")
    assert_nil Collavre::AgentGateway.find_by_tunnel_credential("cgt_unknown")
  end

  test "a token whose digest changed under the lock loses the race" do
    gateway = create_reverse_gateway(connected: false)
    token = gateway.issue_tunnel_registration_token!

    assert_nil gateway.complete_tunnel_registration("#{token}x", name: nil, version: nil)
  end

  test "revoking disconnects the proxy and fails its unfinished jobs" do
    gateway = create_reverse_gateway
    credential = gateway_credential(gateway)
    job = create_tunnel_job(gateway)

    gateway.revoke_tunnel_credential!

    assert_nil Collavre::AgentGateway.find_by_tunnel_credential(credential)
    assert_not gateway.reload.tunnel_registered?
    assert_not gateway.tunnel_connected?
    assert_predicate job.reload, :failed?
    assert_equal "Gateway credential was revoked", job.error_message
  end

  test "connected means registered and polled within the window" do
    gateway = create_reverse_gateway

    assert_predicate gateway, :tunnel_connected?
    assert_not gateway.tunnel_connected?(Time.current + Collavre::GatewayTunnel::CONNECTED_WINDOW + 1.second)
    gateway.update_columns(tunnel_last_seen_at: nil)
    assert_not gateway.tunnel_connected?
  end

  test "polls refresh last seen at most every five seconds unless the name changes" do
    gateway = create_reverse_gateway
    seen = gateway.tunnel_last_seen_at

    gateway.touch_tunnel_seen!(name: "office-1", now: seen + 1.second)
    assert_equal seen, gateway.reload.tunnel_last_seen_at

    gateway.touch_tunnel_seen!(name: "office-2", now: seen + 2.seconds)
    assert_equal "office-2", gateway.reload.tunnel_client_name

    gateway.touch_tunnel_seen!(now: seen + 10.seconds)
    assert_in_delta seen + 10.seconds, gateway.reload.tunnel_last_seen_at, 1
    assert_equal "office-2", gateway.tunnel_client_name
  end

  test "a reverse gateway is only reachable while its tunnel is connected" do
    gateway = create_reverse_gateway
    gateway.update_columns(health_status: Collavre::AgentGateway.health_statuses["ok"], health_checked_at: Time.current)

    assert_predicate gateway, :health_reachable?
    gateway.update_columns(tunnel_last_seen_at: 1.hour.ago)
    assert_not gateway.health_reachable?
  end

  test "switching back to direct forgets the tunnel" do
    gateway = create_reverse_gateway

    gateway.update!(connection_mode: :direct, base_url: "https://proxy.example.com")

    gateway.reload
    assert_nil gateway.tunnel_credential_digest
    assert_nil gateway.tunnel_last_seen_at
    assert_equal "unknown", gateway.health_status
  end

  test "a new credential or a revoke drops the previous proxy's health verdict" do
    gateway = create_reverse_gateway
    stale = 1.hour.ago
    healthy = { health_status: Collavre::AgentGateway.health_statuses["ok"], health_engines: { "claude" => {} },
                health_checked_at: Time.current, updated_at: stale }

    gateway.update_columns(healthy)
    connect_gateway(gateway)
    assert_equal "unknown", gateway.health_status
    assert_empty gateway.health_engines
    assert_operator gateway.updated_at, :>, stale, "probes started against the old credential are voided"

    gateway.update_columns(healthy)
    gateway.revoke_tunnel_credential!
    assert_equal "unknown", gateway.reload.health_status
  end
end
