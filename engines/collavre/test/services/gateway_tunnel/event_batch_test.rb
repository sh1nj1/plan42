require "test_helper"
require_relative "../../support/gateway_tunnel_test_helper"

class GatewayTunnelEventBatchTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  setup do
    @gateway = create_reverse_gateway
    create_tunnel_job(@gateway)
    @job = Collavre::GatewayTunnelJob.claim(@gateway, 1).first
  end

  test "an error event fails the job with the proxy's message" do
    result = apply([ { "seq" => 0, "type" => "error", "message" => "local server unreachable" } ])

    assert_equal :ok, result.status
    assert_predicate @job.reload, :failed?
    assert_equal "Gateway error: local server unreachable", @job.error_message
  end

  test "events after the terminal one in a batch are dropped" do
    apply([ head_event(0), { "seq" => 1, "type" => "end" }, { "seq" => 2, "type" => "chunk", "data_base64" => "" } ])

    assert_equal 2, @job.reload.next_seq
    assert_empty @job.chunks
  end

  test "rejects an end before any head" do
    result = apply([ { "seq" => 0, "type" => "end" } ])

    assert_equal [ :unprocessable_entity, "end before head" ], result.to_a
  end

  test "rejects a head without a valid status and ignores non-hash headers" do
    assert_equal "head requires an HTTP status", apply([ { "seq" => 0, "type" => "head", "status" => 99 } ]).message

    apply([ { "seq" => 0, "type" => "head", "status" => 502, "headers" => "nope" } ])
    assert_equal [ 502, {} ], [ @job.reload.response_status, @job.response_headers ]
  end

  test "rejects invalid or oversized chunk data" do
    assert_equal "chunk data_base64 is not valid base64",
                 apply([ head_event(0), { "seq" => 1, "type" => "chunk", "data_base64" => "%%%" } ]).message

    big = Base64.strict_encode64("x" * (Collavre::GatewayTunnel::EventBatch::MAX_CHUNK_BYTES + 1))
    assert_match(/exceeds/, apply([ head_event(0), { "seq" => 1, "type" => "chunk", "data_base64" => big } ]).message)
    assert_equal 0, @job.reload.next_seq
  end

  test "rejects batches that are not a bounded list of objects" do
    assert_equal :unprocessable_entity, apply(nil).status
    assert_equal :unprocessable_entity, apply([ "x" ]).status
    too_many = Array.new(Collavre::GatewayTunnel::EventBatch::MAX_EVENTS + 1) { |i| { "seq" => i } }
    assert_equal :unprocessable_entity, apply(too_many).status
  end

  test "only integer seqs are accepted" do
    [ "0", 0.0, false, {}, nil ].each do |seq|
      assert_equal :unprocessable_entity, apply([ { "seq" => seq, "type" => "end" } ]).status, seq.inspect
    end
    assert_equal 0, @job.reload.next_seq
  end

  test "a rejected batch rolls back its chunks so the corrected retry succeeds" do
    chunk = { "seq" => 1, "type" => "chunk", "data_base64" => Base64.strict_encode64("hi") }

    assert_equal :conflict, apply([ head_event(0), chunk, { "seq" => 3, "type" => "end" } ]).status
    assert_empty @job.reload.chunks
    assert_equal 0, @job.next_seq

    assert_equal :ok, apply([ head_event(0), chunk, { "seq" => 2, "type" => "end" } ]).status
    assert_equal [ "hi" ], @job.reload.chunks.pluck(:data)
    assert_predicate @job, :completed?
  end

  private

  def apply(events)
    Collavre::GatewayTunnel::EventBatch.new(@job.reload, events).apply
  end

  def head_event(seq)
    { "seq" => seq, "type" => "head", "status" => 200, "headers" => {} }
  end
end
