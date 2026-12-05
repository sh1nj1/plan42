require "test_helper"
require_relative "../../support/gateway_tunnel_test_helper"

class GatewayTunnelExchangeTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  setup do
    @gateway = create_reverse_gateway
    @now = Time.current
    @heads = []
    @chunks = []
  end

  test "queues the request and streams head then chunks until end" do
    script = [
      ->(job) { claim_and_upload(job, [ head(0), chunk(1, "a") ]) },
      ->(job) { upload(job, [ chunk(2, "b"), { "seq" => 3, "type" => "end" } ]) }
    ]

    head = run_exchange(script)

    assert_equal 200, head.status
    assert_equal [ head ], @heads
    assert_equal %w[a b], @chunks
    job = Collavre::GatewayTunnelJob.last
    assert_predicate job, :completed?
    assert_empty job.chunks, "delivered chunks are deleted"
    assert_equal({ "Authorization" => "Bearer k" }, JSON.parse(job.request_headers))
    assert_equal "hello", Base64.strict_decode64(job.request_body)
    assert_equal "POST", job.http_method
  end

  test "never yields a chunk before the head is visible" do
    order = []
    script = [
      # A chunk row visible without its head, as if read mid-commit.
      ->(job) { job.chunks.create!(seq: 1, data: "a", created_at: @now) },
      ->(job) { job.update_columns(response_status: 200, response_headers: {}, next_seq: 2, state: Collavre::GatewayTunnelJob.states["completed"]) }
    ]
    exchange = build_exchange
    steps = script.dup
    exchange.stub(:pause, ->(_s) { steps.shift.call(Collavre::GatewayTunnelJob.last) }) do
      exchange.perform(on_head: ->(_h) { order << :head }, on_chunk: ->(d) { order << d })
    end

    assert_equal [ :head, "a" ], order
  end

  test "an error event surfaces as a gateway error" do
    error = assert_raises(Collavre::GatewayTunnel::Error) do
      run_exchange([ ->(job) { claim_and_upload(job, [ { "seq" => 0, "type" => "error", "message" => "boom" } ]) } ])
    end

    assert_equal "tunnel_gateway_error", error.code
    assert_equal "Gateway error: boom", error.message
  end

  test "a shutdown error event surfaces as a gateway interruption" do
    error = assert_raises(Collavre::GatewayTunnel::Error) do
      run_exchange([ ->(job) { claim_and_upload(job, [ { "seq" => 0, "type" => "error", "message" => "gateway shutting down" } ]) } ])
    end

    assert_equal "tunnel_gateway_interrupted", error.code
    assert_equal Collavre::GatewayTunnel::SHUT_DOWN, error.message
  end

  test "a revoked credential is not a gateway interruption" do
    error = assert_raises(Collavre::GatewayTunnel::Error) do
      run_exchange([ ->(job) { job.fail!("Gateway credential was revoked") } ])
    end

    assert_equal "tunnel_gateway_error", error.code
  end

  test "a cancelled job surfaces as cancelled" do
    error = assert_raises(Collavre::GatewayTunnel::Error) { run_exchange([ ->(job) { job.cancel! } ]) }

    assert_equal "tunnel_cancelled", error.code
    assert_equal "Reverse tunnel request ended without a response", error.message
  end

  test "fails the job once the proxy goes silent past the liveness window" do
    script = [
      ->(job) { claim_and_upload(job, [ head(0) ]) },
      ->(_job) { @now += Collavre::GatewayTunnel::LIVENESS + 1.second }
    ]

    error = assert_raises(Collavre::GatewayTunnel::Error) { run_exchange(script) }

    assert_equal "Gateway stopped responding", error.message
    assert_equal "tunnel_gateway_interrupted", error.code
    assert_predicate Collavre::GatewayTunnelJob.last, :failed?
  end

  test "times out when no proxy is connected" do
    @gateway.update_columns(tunnel_last_seen_at: nil)

    error = assert_raises(Collavre::GatewayTunnel::Error) do
      run_exchange([ ->(_job) { @now += Collavre::GatewayTunnel::NOT_CONNECTED_TIMEOUT + 1.second } ])
    end

    assert_equal "Reverse tunnel gateway is not connected", error.message
    assert_equal "tunnel_gateway_interrupted", error.code
  end

  test "a deadline or idle timeout cancels the job" do
    error = assert_raises(Collavre::GatewayTunnel::Error) do
      run_exchange([ ->(_job) { @now += 6.seconds } ], deadline: @now + 5.seconds)
    end
    assert_equal "tunnel_timeout", error.code
    assert_predicate Collavre::GatewayTunnelJob.last, :cancelled?

    script = [
      ->(job) { claim_and_upload(job, [ head(0) ]) },
      ->(job) { upload(job, []) && (@now += 3.seconds) },
      ->(job) { upload(job, []) && (@now += 3.seconds) }
    ]
    error = assert_raises(Collavre::GatewayTunnel::Error) { run_exchange(script, idle_timeout: 5) }
    assert_equal "tunnel_timeout", error.code
  end

  test "a caller that stops reading cancels the job so the proxy gets 410" do
    script = [ ->(job) { claim_and_upload(job, [ head(0), chunk(1, "a") ]) } ]
    exchange = build_exchange

    assert_raises(Interrupt) do
      drive(exchange, script, on_chunk: ->(_data) { raise Interrupt })
    end

    job = Collavre::GatewayTunnelJob.last
    assert_predicate job, :cancelled?
    assert_equal :gone, Collavre::GatewayTunnel::EventBatch.new(job, []).apply.status
  end

  test "backs off while idle and resets after progress" do
    pauses = []
    script = [
      ->(_job) { },
      ->(_job) { },
      ->(job) { claim_and_upload(job, [ head(0) ]) },
      ->(job) { upload(job, [ { "seq" => 1, "type" => "end" } ]) }
    ]

    run_exchange(script, pauses: pauses)

    assert_equal [ 0.2, 0.4, 0.5, 0.1 ], pauses
  end

  test "defaults to the wall clock" do
    exchange = Collavre::GatewayTunnel::Exchange.new(gateway: @gateway, method: :get, path: "/health", headers: {}, body: nil)

    error = assert_raises(Collavre::GatewayTunnel::Error) { drive(exchange, [ ->(job) { job.cancel! } ]) }

    assert_equal "tunnel_cancelled", error.code
  end

  test "pause sleeps" do
    assert_equal 0, build_exchange.send(:pause, 0)
  end

  private

  def build_exchange(**options)
    Collavre::GatewayTunnel::Exchange.new(
      gateway: @gateway, method: :post, path: "/v1/chat/completions",
      headers: { Authorization: "Bearer k" }, body: "hello", clock: -> { @now }, **options
    )
  end

  def run_exchange(script, pauses: [], **options)
    drive(build_exchange(**options), script, pauses: pauses)
  end

  def drive(exchange, script, pauses: [], on_chunk: ->(data) { @chunks << data })
    steps = script.dup
    exchange.stub(:pause, ->(seconds) {
      pauses << seconds
      step = steps.shift or raise "script exhausted"
      step.call(Collavre::GatewayTunnelJob.last)
    }) do
      exchange.perform(on_head: ->(head) { @heads << head }, on_chunk: on_chunk)
    end
  end

  def claim_and_upload(job, events)
    Collavre::GatewayTunnelJob.claim(@gateway, 1, now: @now)
    upload(job, events)
  end

  def upload(job, events)
    Collavre::GatewayTunnel::EventBatch.new(job.reload, events, now: @now).apply
  end

  def head(seq)
    { "seq" => seq, "type" => "head", "status" => 200, "headers" => { "content-type" => "text/event-stream" } }
  end

  def chunk(seq, data)
    { "seq" => seq, "type" => "chunk", "data_base64" => Base64.strict_encode64(data) }
  end
end
