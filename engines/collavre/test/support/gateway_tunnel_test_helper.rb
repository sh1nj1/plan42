# frozen_string_literal: true

module GatewayTunnelTestHelper
  def create_reverse_gateway(owner: users(:two), name: "Office proxy", connected: true, **attributes)
    gateway = Collavre::AgentGateway.create!(
      owner: owner, name: name, connection_mode: :reverse, admin_key: "admin", completion_key: "completion",
      **attributes
    )
    return gateway unless connected

    credential = connect_gateway(gateway)
    gateway.instance_variable_set(:@test_credential, credential)
    gateway
  end

  def connect_gateway(gateway)
    token = gateway.issue_tunnel_registration_token!
    _registered, credential = Collavre::AgentGateway.register_tunnel(token, name: "office-1", version: "0.1.0")
    gateway.reload
    credential
  end

  def gateway_credential(gateway)
    gateway.instance_variable_get(:@test_credential)
  end

  def create_tunnel_job(gateway, **attributes)
    gateway.tunnel_jobs.create!(
      http_method: "POST", path: "/v1/chat/completions",
      request_headers: { "Authorization" => "Bearer completion" }.to_json,
      request_body: Base64.strict_encode64("{}"), **attributes
    )
  end
end
