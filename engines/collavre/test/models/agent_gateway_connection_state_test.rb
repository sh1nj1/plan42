require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class AgentGatewayConnectionStateTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  OK = 1
  DOWN = 3
  UNREACHABLE = 4

  setup do
    @gateway = Collavre::AgentGateway.create!(
      owner: users(:two), name: "Direct proxy", base_url: "https://proxy.example.com",
      admin_key: "admin", completion_key: "completion"
    )
  end

  test "a gateway nobody has probed is unknown, not offline" do
    assert_equal :unknown, @gateway.connection_state
  end

  test "a fresh healthy verdict is online and a degraded one still is" do
    [ OK, 2 ].each do |status|
      @gateway.update_columns(health_status: status, health_checked_at: Time.current)
      assert_equal :online, @gateway.connection_state
    end
  end

  test "a fresh down or unreachable verdict is offline" do
    [ DOWN, UNREACHABLE ].each do |status|
      @gateway.update_columns(health_status: status, health_checked_at: Time.current)
      assert_equal :offline, @gateway.connection_state
    end
  end

  test "a stale verdict is unknown whichever way it pointed" do
    stale = (Collavre::AgentGateway::HEALTH_TTL + 1.second).ago

    [ OK, DOWN ].each do |status|
      @gateway.update_columns(health_status: status, health_checked_at: stale)
      assert_equal :unknown, @gateway.connection_state
    end
  end

  test "a deactivated gateway is inactive even with a healthy verdict" do
    @gateway.update_columns(health_status: OK, health_checked_at: Time.current, active: false)

    assert_equal :inactive, @gateway.connection_state
  end

  test "a connected tunnel counts as online until its first probe says otherwise" do
    gateway = create_reverse_gateway
    assert_predicate gateway, :health_unknown?
    assert_equal :online, gateway.connection_state

    gateway.update_columns(health_status: DOWN, health_checked_at: Time.current)
    assert_equal :offline, gateway.connection_state

    gateway.update_columns(health_status: OK, health_checked_at: (Collavre::AgentGateway::HEALTH_TTL + 1.second).ago)
    assert_equal :unknown, gateway.connection_state
  end

  test "a registered tunnel that stopped polling is offline despite a healthy verdict" do
    gateway = create_reverse_gateway
    gateway.update_columns(
      health_status: OK, health_checked_at: Time.current,
      tunnel_last_seen_at: (Collavre::GatewayTunnel::CONNECTED_WINDOW + 1.second).ago
    )

    assert_equal :offline, gateway.connection_state
  end

  test "a reverse gateway no proxy has registered with is unknown" do
    assert_equal :unknown, create_reverse_gateway(connected: false).connection_state
  end
end
