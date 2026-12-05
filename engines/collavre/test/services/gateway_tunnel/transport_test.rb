require "test_helper"
require_relative "../../support/gateway_tunnel_test_helper"

class GatewayTunnelTransportTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  # Stands in for the database round trip; the Exchange has its own tests.
  class FakeExchange
    def initialize(head: nil, chunks: [], error: nil)
      @head = head
      @chunks = chunks
      @error = error
    end

    def perform(on_head:, on_chunk:)
      raise @error if @error

      on_head.call(@head)
      @chunks.each { |chunk| on_chunk.call(chunk) }
      @head
    end
  end

  setup do
    @gateway = create_reverse_gateway
    @head = Collavre::GatewayTunnel::Exchange::Head.new(200, { "content-type" => "application/json" })
  end

  test "transport follows the connection mode" do
    direct = Collavre::AgentGateway.create!(owner: users(:two), name: "Direct", base_url: "https://p.example.com", admin_key: "a")

    assert_kind_of Collavre::CliProxy::Transport::Http, Collavre::CliProxy::Transport.for(direct)
    assert_equal Collavre::CliProxy::SafeNetHttpAdapter, Collavre::CliProxy::Transport.for(direct).faraday_adapter
    assert_nil Collavre::CliProxy::Transport.for(direct).unreachable_reason
    tunnel = Collavre::CliProxy::Transport.for(@gateway)
    assert_equal Collavre::GatewayTunnel::FaradayAdapter, tunnel.faraday_adapter
    assert_kind_of Collavre::GatewayTunnel::HttpClient,
                   tunnel.http_client(open_timeout: 1, read_timeout: 2, max_response_bytes: nil, request_timeout: nil)
  end

  test "an admin-owned direct gateway is not pinned" do
    direct = Collavre::AgentGateway.create!(owner: users(:one), name: "Lan", base_url: "http://10.0.0.5:3456", admin_key: "a")

    assert_nil Collavre::CliProxy::Transport.for(direct).faraday_adapter
  end

  test "a tunnel without a fresh poll is unreachable" do
    assert_nil Collavre::CliProxy::Transport.for(@gateway).unreachable_reason

    @gateway.update_columns(tunnel_last_seen_at: 1.hour.ago)
    assert_equal "Reverse tunnel gateway is not connected", Collavre::CliProxy::Transport.for(@gateway).unreachable_reason

    @gateway.revoke_tunnel_credential!
    assert_equal "Reverse tunnel gateway is not registered", Collavre::CliProxy::Transport.for(@gateway).unreachable_reason
  end

  test "the CLI proxy client speaks through the tunnel" do
    captured = nil
    fake = ->(**kwargs) { captured = kwargs; FakeExchange.new(head: @head, chunks: [ '{"data":', '[{"engine":"codex"}]}' ]) }

    Collavre::GatewayTunnel::Exchange.stub(:new, fake) do
      assert_equal [ { "engine" => "codex" } ], Collavre::CliProxy::Client.new(gateway: @gateway).engines["data"]
    end

    assert_equal "/v1/auth/engines", captured[:path]
    assert_equal :get, captured[:method]
    assert_equal "Bearer admin", captured[:headers]["Authorization"]
    assert_in_delta Time.current + Collavre::CliProxy::Client::DEFAULT_OPEN_TIMEOUT + Collavre::CliProxy::Client::DEFAULT_READ_TIMEOUT,
                    captured[:deadline], 2
  end

  test "tunnel HTTP responses carry status, posts and deletes" do
    client = Collavre::GatewayTunnel::HttpClient.new(gateway: @gateway, timeout: 5)
    not_found = Collavre::GatewayTunnel::Exchange::Head.new(404, {})
    bodies = []
    fake = ->(**kwargs) { bodies << [ kwargs[:method], kwargs[:body] ]; FakeExchange.new(head: not_found) }

    Collavre::GatewayTunnel::Exchange.stub(:new, fake) do
      response = client.post("http://x/v1/provision/sync", body: "{}", headers: {})
      assert_not response.success?
      assert_equal [ 404, "Not Found" ], [ response.code, response.message ]
      assert_nil response.json
      client.delete("http://x/v1/provision/items/skill/a")
    end

    assert_equal [ [ :post, "{}" ], [ :delete, nil ] ], bodies
  end

  test "tunnel HTTP failures map to the HTTP client's errors" do
    client = Collavre::GatewayTunnel::HttpClient.new(gateway: @gateway, timeout: 5, max_response_bytes: 3)
    failing = ->(**) { FakeExchange.new(error: Collavre::GatewayTunnel::Error.new("down", code: "tunnel_gateway_error")) }

    Collavre::GatewayTunnel::Exchange.stub(:new, failing) do
      assert_raises(Collavre::HttpClient::ConnectionError) { client.get("http://x/health") }
    end
    Collavre::GatewayTunnel::Exchange.stub(:new, ->(**) { FakeExchange.new(head: @head, chunks: [ "toolong" ]) }) do
      assert_raises(Collavre::HttpClient::ResponseTooLarge) { client.get("http://x/health") }
    end
  end

  test "the Faraday adapter streams chunks to on_data with the status already set" do
    seen = []
    captured = nil
    fake = ->(**kwargs) { captured = kwargs; FakeExchange.new(head: @head, chunks: %w[ab cd]) }
    connection = Faraday.new(@gateway.completion_base_url) { |f| f.adapter Collavre::GatewayTunnel::FaradayAdapter }

    response = Collavre::GatewayTunnel::Exchange.stub(:new, fake) do
      connection.post("chat/completions", "{}", "Authorization" => "Bearer completion") do |request|
        request.options.timeout = 9
        request.options.on_data = ->(chunk, bytes, env) { seen << [ chunk, bytes, env.status ] }
      end
    end

    assert_equal [ [ "ab", 2, 200 ], [ "cd", 4, 200 ] ], seen
    assert_equal "", response.body
    assert_equal "/v1/chat/completions", captured[:path]
    assert_equal "Bearer completion", captured[:headers]["Authorization"]
    assert_equal 9, captured[:idle_timeout]
    assert_equal "application/json", response.headers["content-type"]
  end

  test "the Faraday adapter buffers a non-streaming body" do
    connection = Faraday.new(@gateway.completion_base_url) { |f| f.adapter Collavre::GatewayTunnel::FaradayAdapter }

    response = Collavre::GatewayTunnel::Exchange.stub(:new, ->(**) { FakeExchange.new(head: @head, chunks: %w[{ }]) }) do
      connection.get("models")
    end

    assert_equal [ 200, "{}" ], [ response.status, response.body ]
  end

  test "the Faraday adapter maps tunnel errors to Faraday errors" do
    connection = Faraday.new(@gateway.completion_base_url) { |f| f.adapter Collavre::GatewayTunnel::FaradayAdapter }
    timeout = ->(**) { FakeExchange.new(error: Collavre::GatewayTunnel::Error.new("slow", code: "tunnel_timeout")) }

    Collavre::GatewayTunnel::Exchange.stub(:new, timeout) do
      assert_raises(Faraday::TimeoutError) { connection.get("models") }
    end
    gone = ->(**) { FakeExchange.new(error: Collavre::GatewayTunnel::Error.new("Gateway error: gateway shutting down", code: "tunnel_gateway_interrupted")) }
    Collavre::GatewayTunnel::Exchange.stub(:new, gone) do
      error = assert_raises(Collavre::GatewayTunnel::Interrupted) { connection.get("models") }
      assert_kind_of Faraday::ConnectionFailed, error
      assert_equal "Gateway error: gateway shutting down", error.message
    end
    [ %w[stopped tunnel_cancelled], [ "Gateway error: boom", "tunnel_gateway_error" ] ].each do |message, code|
      failed = ->(**) { FakeExchange.new(error: Collavre::GatewayTunnel::Error.new(message, code: code)) }
      Collavre::GatewayTunnel::Exchange.stub(:new, failed) do
        error = assert_raises(Faraday::ConnectionFailed) { connection.get("models") }
        assert_not_kind_of Collavre::GatewayTunnel::Interrupted, error
      end
    end
    assert_raises(Faraday::ConnectionFailed) { Faraday.new("http://example.com") { |f| f.adapter Collavre::GatewayTunnel::FaradayAdapter }.get("/") }

    @gateway.update!(active: false)
    error = assert_raises(Faraday::ConnectionFailed) { connection.get("models") }
    assert_not_kind_of Collavre::GatewayTunnel::Interrupted, error
  end
end
