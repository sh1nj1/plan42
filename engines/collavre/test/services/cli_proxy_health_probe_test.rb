require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class CliProxyHealthProbeTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  class FakeClient
    attr_reader :calls

    def initialize(ready:, live: { "status" => "ok", "provider" => "claude-code-cli" }, on_ready: nil)
      @ready = ready
      @live = live
      @on_ready = on_ready
      @calls = []
    end

    def health_ready
      @calls << :health_ready
      @on_ready&.call
      @ready.is_a?(Exception) ? raise(@ready) : @ready
    end

    def health_live
      @calls << :health_live
      @live.is_a?(Exception) ? raise(@live) : @live
    end
  end

  setup do
    @gateway = Collavre::AgentGateway.create!(
      owner: users(:two),
      name: "Probe proxy #{SecureRandom.hex(3)}",
      base_url: "https://proxy.example.com",
      admin_key: "admin",
      completion_key: "completion"
    )
  end

  test "records the rollup and the per-engine detail" do
    engines = { "mode" => "host", "items" => { "codex" => { "state" => "authenticated" } } }
    probe(ready: { "status" => "degraded", "engines" => engines })

    @gateway.reload
    assert_predicate @gateway, :health_degraded?
    assert_equal engines, @gateway.health_engines
    assert_nil @gateway.health_error
    assert_in_delta Time.current, @gateway.health_checked_at, 5
  end

  test "bounds the complete health request by the open and read timeout budget" do
    probe = Collavre::CliProxy::HealthProbe.new(gateway: @gateway)
    client = probe.instance_variable_get(:@client)
    http_client = client.instance_variable_get(:@http_client)

    assert_equal Collavre::CliProxy::HealthProbe::REQUEST_TIMEOUT,
                 http_client.instance_variable_get(:@request_timeout)
  end

  test "persists only bounded engine state fields" do
    items = (Collavre::CliProxy::HealthProbe::ENGINE_LIMIT + 5).times.to_h do |index|
      [ "engine_#{index}", { "state" => "authenticated", "detail" => "x" * 1_000 } ]
    end
    probe(ready: {
      "status" => "ok",
      "engines" => { "mode" => "host", "items" => items, "ignored" => "x" * 1_000 }
    })

    engines = @gateway.reload.health_engines
    assert_equal %w[items mode], engines.keys.sort
    assert_equal Collavre::CliProxy::HealthProbe::ENGINE_LIMIT, engines.fetch("items").size
    assert_equal({ "state" => "authenticated" }, engines.dig("items", "engine_0"))
  end

  test "records a down readiness verdict" do
    probe(ready: { "status" => "down", "engines" => { "ready" => 0, "total" => 2 } })

    assert_predicate @gateway.reload, :health_down?
    assert_not @gateway.health_reachable?
  end

  test "a transport failure is a verdict, not an exception" do
    error = Collavre::CliProxy::Client::Error.new("connection refused", code: "proxy_unreachable")
    probe(ready: error)

    @gateway.reload
    assert_predicate @gateway, :health_unreachable?
    assert_equal "connection refused", @gateway.health_error
    assert_empty @gateway.health_engines
  end

  test "a body this Collavre has no name for is not read as ok" do
    probe(ready: { "status" => "brand-new-rollup", "engines" => { "ready" => 1, "total" => 1 } })

    assert_predicate @gateway.reload, :health_unknown?
    assert_not @gateway.health_reachable?
  end

  test "does not accept a generic readiness response from an unrelated service" do
    probe(ready: { "status" => "ok" })

    @gateway.reload
    assert_predicate @gateway, :health_unreachable?
    assert_equal "Invalid readiness response from CLI proxy", @gateway.health_error
  end

  # A proxy older than the liveness/readiness split has no /health/ready. Reading
  # that 404 as unreachable would take every agent on an entirely healthy older
  # gateway offline the moment this feature ships.
  test "falls back to liveness when the readiness route does not exist" do
    client = FakeClient.new(ready: Collavre::CliProxy::Client::Error.new("Not Found", status: 404))
    Collavre::CliProxy::HealthProbe.new(gateway: @gateway, client: client).call

    assert_equal %i[health_ready health_live], client.calls
    @gateway.reload
    assert_predicate @gateway, :health_degraded?
    assert_match(/liveness only/, @gateway.health_error)
    assert @gateway.health_reachable?, "an older gateway that answers still serves"
  end

  test "an older proxy that does not answer at all is unreachable" do
    client = FakeClient.new(
      ready: Collavre::CliProxy::Client::Error.new("Not Found", status: 404),
      live: Collavre::CliProxy::Client::Error.new("connection refused")
    )
    Collavre::CliProxy::HealthProbe.new(gateway: @gateway, client: client).call

    assert_predicate @gateway.reload, :health_unreachable?
  end

  test "does not accept an unrelated successful legacy health response" do
    client = FakeClient.new(
      ready: Collavre::CliProxy::Client::Error.new("Not Found", status: 404),
      live: { "status" => "ok" }
    )
    Collavre::CliProxy::HealthProbe.new(gateway: @gateway, client: client).call

    @gateway.reload
    assert_predicate @gateway, :health_unreachable?
    assert_equal "Invalid liveness response from CLI proxy", @gateway.health_error
  end

  test "discards a verdict when the gateway configuration changes during the probe" do
    @gateway.update_columns(health_status: 1, health_checked_at: Time.current)
    client = FakeClient.new(
      ready: { "status" => "ok", "engines" => {} },
      on_ready: -> { @gateway.update!(base_url: "https://replacement.example.com") }
    )

    Collavre::CliProxy::HealthProbe.new(gateway: @gateway, client: client).call

    @gateway.reload
    assert_predicate @gateway, :health_unknown?
    assert_nil @gateway.health_checked_at
  end

  test "recording a verdict does not touch the row a user edits" do
    updated_at = @gateway.updated_at
    probe(ready: { "status" => "ok", "engines" => { "mode" => "host", "items" => {} } })

    assert_equal updated_at.to_i, @gateway.reload.updated_at.to_i
  end

  test "truncates an error too long for the column" do
    probe(ready: Collavre::CliProxy::Client::Error.new("x" * 500))

    assert_equal Collavre::CliProxy::HealthProbe::ERROR_LIMIT, @gateway.reload.health_error.length
  end

  test "a disconnected reverse gateway is unreachable without relaying a probe" do
    gateway = create_reverse_gateway(name: "Tunnel probe")
    gateway.update_columns(tunnel_last_seen_at: 1.hour.ago)
    client = FakeClient.new(ready: { "status" => "ok", "engines" => { "ready" => 1, "total" => 1 } })

    Collavre::CliProxy::HealthProbe.new(gateway: gateway, client: client).call

    assert_empty client.calls
    assert_equal [ "unreachable", "Reverse tunnel gateway is not connected" ],
                 [ gateway.reload.health_status, gateway.health_error ]
  end

  test "a connected reverse gateway relays readiness and stays degraded when the relay fails" do
    gateway = create_reverse_gateway(name: "Tunnel probe")
    ready = { "status" => "ok", "engines" => { "ready" => 1, "total" => 1 } }
    Collavre::CliProxy::HealthProbe.new(gateway: gateway, client: FakeClient.new(ready: ready)).call
    assert_equal "ok", gateway.reload.health_status

    failure = Collavre::CliProxy::Client::Error.new("Gateway did not accept the request", code: "proxy_unreachable")
    Collavre::CliProxy::HealthProbe.new(gateway: gateway, client: FakeClient.new(ready: failure)).call
    assert_equal [ "degraded", "Gateway did not accept the request" ], [ gateway.reload.health_status, gateway.health_error ]
  end

  RUNTIME = {
    "schema" => 1, "os" => { "family" => "linux", "version" => "6", "arch" => "x64" }, "cpuCount" => 8,
    "engines" => { "codex" => "0.61.0" }, "labels" => [ "gpu" ]
  }.freeze

  test "stores the validated runtime report of a readiness answer" do
    runtime = RUNTIME.merge("hostname" => "build-01", "tools" => { "vim" => "9.1" })
    probe(ready: { "status" => "ok", "engines" => { "ready" => 1, "total" => 1 }, "runtime" => runtime })

    @gateway.reload
    assert_equal RUNTIME, @gateway.runtime_manifest
    assert_in_delta Time.current, @gateway.runtime_reported_at, 5
  end

  test "a proxy that reports no runtime clears the previous report" do
    @gateway.update_columns(runtime_manifest: RUNTIME, runtime_reported_at: 1.hour.ago)

    probe(ready: { "status" => "ok", "engines" => { "ready" => 1, "total" => 1 } })

    assert_equal [ {}, nil ], [ @gateway.reload.runtime_manifest, @gateway.runtime_reported_at ]
  end

  test "a runtime report with nothing usable is no report" do
    probe(ready: { "status" => "ok", "engines" => { "ready" => 1, "total" => 1 }, "runtime" => { "cpuCount" => "many" } })

    assert_equal [ {}, nil ], [ @gateway.reload.runtime_manifest, @gateway.runtime_reported_at ]
  end

  test "an unreachable or invalid answer keeps the last runtime report" do
    reported_at = 1.hour.ago.change(usec: 0)
    @gateway.update_columns(runtime_manifest: RUNTIME, runtime_reported_at: reported_at)

    probe(ready: Collavre::CliProxy::Client::Error.new("connection refused", code: "proxy_unreachable"))
    probe(ready: { "status" => "ok", "runtime" => { "cpuCount" => 1 } })

    @gateway.reload
    assert_predicate @gateway, :health_unreachable?
    assert_equal [ RUNTIME, reported_at ], [ @gateway.runtime_manifest, @gateway.runtime_reported_at ]
  end

  test "a proxy that predates readiness has no runtime report" do
    @gateway.update_columns(runtime_manifest: RUNTIME, runtime_reported_at: 1.hour.ago)

    probe(ready: Collavre::CliProxy::Client::Error.new("Not Found", status: 404))

    assert_equal [ {}, nil ], [ @gateway.reload.runtime_manifest, @gateway.runtime_reported_at ]
  end

  test "a reverse gateway stores its relayed runtime and keeps it when a relay fails" do
    gateway = create_reverse_gateway(name: "Tunnel runtime")
    ready = { "status" => "ok", "engines" => { "ready" => 1, "total" => 1 }, "runtime" => RUNTIME }
    Collavre::CliProxy::HealthProbe.new(gateway: gateway, client: FakeClient.new(ready: ready)).call
    assert_equal RUNTIME, gateway.reload.runtime_manifest

    failure = Collavre::CliProxy::Client::Error.new("relay failed", code: "proxy_unreachable")
    Collavre::CliProxy::HealthProbe.new(gateway: gateway, client: FakeClient.new(ready: failure)).call
    assert_equal [ "degraded", RUNTIME ], [ gateway.reload.health_status, gateway.runtime_manifest ]
    assert gateway.runtime_reported_at
  end

  private

  def probe(ready:)
    Collavre::CliProxy::HealthProbe.new(gateway: @gateway, client: FakeClient.new(ready: ready)).call
  end
end
