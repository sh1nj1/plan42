# frozen_string_literal: true

require_relative "gateway_tunnel_test_helper"

module ExecutionLocationTestHelper
  include GatewayTunnelTestHelper

  MAC_RUNTIME = {
    "schema" => 1, "os" => { "family" => "macos", "version" => "15", "arch" => "arm64" },
    "engines" => { "claude" => "2.1.3", "codex" => "0.61.0", "gemini" => nil },
    "tools" => { "xcode" => "16.2", "git" => "2.47.1" }, "labels" => [ "ios-build", "gpu" ],
    "slots" => { "active" => 1, "max" => 4 }
  }.freeze

  def create_direct_gateway(name: "Build Mac", runtime: MAC_RUNTIME, owner: users(:two))
    gateway = Collavre::AgentGateway.create!(
      owner: owner, name: name, base_url: "https://proxy.example.com", admin_key: "admin", completion_key: "completion"
    )
    report_runtime(gateway, runtime) if runtime
    gateway
  end

  def report_runtime(gateway, runtime, at: 3.minutes.ago)
    gateway.update_columns(runtime_manifest: runtime, runtime_reported_at: at)
    gateway.reload
  end

  def record_call(task:, gateway:, engine: "codex", version: "0.61.0", at: Time.current, agent: task&.agent, **attributes)
    key = SecureRandom.uuid
    Collavre::LlmUsage.create!(
      event_key: key, execution_id: key, vendor: "cli_proxy", model: "cli-proxy/default", occurred_at: at,
      measurement: "run", requester_kind: "unknown", task_id: task&.id, agent_id: agent&.id,
      agent_gateway_id: gateway&.id, runtime_engine: engine, runtime_engine_version: version, **attributes
    )
  end
end
