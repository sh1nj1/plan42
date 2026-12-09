# frozen_string_literal: true

require "test_helper"
require "ostruct"
require "webmock/minitest"
require_relative "../support/gateway_tunnel_test_helper"

class CliProxyCallRuntimeTest < ActiveSupport::TestCase
  include GatewayTunnelTestHelper

  CallRuntime = Collavre::CliProxy::CallRuntime
  SSE = [
    { "choices" => [ { "delta" => { "role" => "assistant", "content" => "Hel" } } ] },
    { "choices" => [ { "delta" => { "content" => "lo" }, "finish_reason" => "stop" } ],
      "usage" => { "prompt_tokens" => 5, "completion_tokens" => 2 } }
  ].map { |event| "data: #{event.to_json}\n\n" }.join + "data: [DONE]\n\n"

  class FakeExchange
    def initialize(head, body)
      @head = head
      @body = body
    end

    def perform(on_head:, on_chunk:)
      on_head.call(@head)
      on_chunk.call(@body)
      @head
    end
  end

  setup do
    @owner = users(:one)
    @creative = Collavre::Creative.create!(description: "Runtime", user: @owner)
  end

  def cli_agent(gateway, name: "Runtime agent")
    Collavre::User.create!(
      name: name, email: "#{name.parameterize}-#{SecureRandom.hex(3)}@ai.local", password: SecureRandom.hex(24),
      system_prompt: "Help", llm_vendor: "cli_proxy", llm_model: "paperclip/claude_local",
      created_by_id: @owner.id, agent_gateway: gateway
    )
  end

  def direct_gateway(name: "Direct runtime", base_url: "https://proxy.example.com")
    Collavre::AgentGateway.create!(owner: @owner, name: name, base_url: base_url, admin_key: "admin",
                                   completion_key: "completion", identity_secret: "i" * 32)
  end

  def task_for(agent)
    Collavre::Task.create!(name: "Runtime task", agent: agent, creative: @creative, status: "running")
  end

  def chat(agent, task, log_interactions: true)
    client = Collavre::AiClient.new(vendor: "cli_proxy", model: agent.llm_model, system_prompt: "Help",
                                    context: { user: agent, task: task, creative: @creative }.compact,
                                    log_interactions: log_interactions)
    client.chat([ { role: "user", text: "hi" } ]) { |_delta| }
  end

  def stub_completion(base_url, headers)
    stub_request(:post, "#{base_url}/v1/chat/completions").to_return(
      status: 200, body: SSE, headers: { "Content-Type" => "text/event-stream" }.merge(headers)
    )
  end

  test "reads validated engine headers case-insensitively" do
    headers = Faraday::Utils::Headers.new.update("x-runtime-engine" => "claude", "x-runtime-engine-version" => "2.1.3")
    assert_equal({ runtime_engine: "claude", runtime_engine_version: "2.1.3" }, CallRuntime.from_headers(headers))
    assert_equal({ runtime_engine: "codex", runtime_engine_version: "0.61.0" },
                 CallRuntime.from_headers("x-runtime-engine" => [ "codex" ], "X-Runtime-Engine-Version" => "0.61.0"))
  end

  test "drops header values outside the contract" do
    headers = { "X-Runtime-Engine" => "Claude Code", "X-Runtime-Engine-Version" => "2.1.3 (Claude Code)" }
    assert_equal({ runtime_engine: nil, runtime_engine_version: nil }, CallRuntime.from_headers(headers))
    assert_equal({ runtime_engine: nil, runtime_engine_version: nil }, CallRuntime.from_headers({}))
    assert_equal({}, CallRuntime.from_headers(nil))
    assert_equal({}, CallRuntime.from_response(RubyLLM::Message.new(role: :assistant, content: "x")))
    assert_equal({}, CallRuntime.from_response(nil))
  end

  test "the recorder stamps each response with its gateway and its own engine headers" do
    gateway = direct_gateway
    agent = cli_agent(gateway)
    recorder = Collavre::LlmUsage::Recorder.new(context: { user: agent }, vendor: "cli_proxy", model: "m")
    recorder.bind_gateway(gateway)
    [ { "X-Runtime-Engine" => "claude", "X-Runtime-Engine-Version" => "2.1.3" }, {} ].each do |headers|
      raw = OpenStruct.new(headers: Faraday::Utils::Headers.new.update(headers))
      recorder.record(RubyLLM::Message.new(role: :assistant, content: "x", raw: raw))
    end
    recorder.finish

    rows = Collavre::LlmUsage.where(execution_id: recorder.execution_id).order(:id)
    assert_equal [ [ gateway.id, "claude", "2.1.3" ], [ gateway.id, nil, nil ] ],
                 rows.pluck(:agent_gateway_id, :runtime_engine, :runtime_engine_version)
    assert_equal gateway, rows.first.agent_gateway
  end

  test "without a gateway the recorder ignores engine headers" do
    recorder = Collavre::LlmUsage::Recorder.new(context: {}, vendor: "openai", model: "m")
    raw = OpenStruct.new(headers: { "X-Runtime-Engine" => "claude" })
    recorder.record(RubyLLM::Message.new(role: :assistant, content: "x", raw: raw))

    assert_equal [ nil, nil ], Collavre::LlmUsage.last.slice(:agent_gateway_id, :runtime_engine).values
  end

  test "a streamed direct call records the gateway and engine that ran it" do
    gateway = direct_gateway
    agent = cli_agent(gateway)
    task = task_for(agent)
    stub_completion("https://proxy.example.com",
                    "X-Runtime-Engine" => "claude", "X-Runtime-Engine-Version" => "2.1.3")

    assert_equal "Hello", chat(agent, task)

    usage = Collavre::LlmUsage.last
    assert_equal [ gateway.id, "claude", "2.1.3" ], [ usage.agent_gateway_id, usage.runtime_engine, usage.runtime_engine_version ]
    assert_equal gateway.id, task.reload.last_agent_gateway_id
    assert_equal gateway, task.last_agent_gateway
  end

  test "an older proxy without engine headers still records the gateway" do
    gateway = direct_gateway
    agent = cli_agent(gateway)
    stub_completion("https://proxy.example.com", {})

    chat(agent, task_for(agent))

    assert_equal [ gateway.id, nil, nil ], Collavre::LlmUsage.last.slice(:agent_gateway_id, :runtime_engine, :runtime_engine_version).values
  end

  test "a reverse tunnel call relays the engine headers" do
    gateway = create_reverse_gateway(owner: @owner, name: "Tunnel runtime")
    agent = cli_agent(gateway)
    task = task_for(agent)
    head = Collavre::GatewayTunnel::Exchange::Head.new(
      200, { "content-type" => "text/event-stream", "x-runtime-engine" => "codex", "x-runtime-engine-version" => "0.61.0" }
    )

    Collavre::GatewayTunnel::Exchange.stub(:new, ->(**) { FakeExchange.new(head, SSE) }) do
      assert_equal "Hello", chat(agent, task)
    end

    usage = Collavre::LlmUsage.last
    assert_equal [ gateway.id, "codex", "0.61.0" ], [ usage.agent_gateway_id, usage.runtime_engine, usage.runtime_engine_version ]
    assert_equal gateway.id, task.reload.last_agent_gateway_id
  end

  test "each retry is its own execution on the gateway it ran on, and reassignment rewrites nothing" do
    first = direct_gateway
    second = direct_gateway(name: "Second runtime", base_url: "https://second.example.com")
    agent = cli_agent(first)
    task = task_for(agent)
    stub_completion("https://proxy.example.com", "X-Runtime-Engine" => "claude")
    stub_completion("https://second.example.com", "X-Runtime-Engine" => "codex")

    chat(agent, task)
    agent.update!(agent_gateway: second)
    chat(agent.reload, task)

    rows = Collavre::LlmUsage.order(:id).last(2)
    assert_equal 2, rows.map(&:execution_id).uniq.size
    assert_equal [ [ first.id, "claude" ], [ second.id, "codex" ] ], rows.map { |row| [ row.agent_gateway_id, row.runtime_engine ] }
    assert_equal second.id, task.reload.last_agent_gateway_id
  end

  test "a call without a task, or without usage logging, still records what it can" do
    gateway = direct_gateway
    agent = cli_agent(gateway)
    task = task_for(agent)
    stub_completion("https://proxy.example.com", "X-Runtime-Engine" => "claude")

    chat(agent, nil)
    assert_equal [ gateway.id, nil ], Collavre::LlmUsage.last.slice(:agent_gateway_id, :task_id).values

    assert_no_difference("Collavre::LlmUsage.count") { chat(agent, task, log_interactions: false) }
    assert_equal gateway.id, task.reload.last_agent_gateway_id

    task.stub(:update_columns, ->(*) { flunk "an unchanged gateway is not rewritten" }) { chat(agent, task) }
    assert_equal [ gateway.id, "claude" ], Collavre::LlmUsage.last.slice(:agent_gateway_id, :runtime_engine).values
  end

  test "a gateway lookup failure does not fail the call" do
    gateway = direct_gateway
    agent = cli_agent(gateway)
    task = task_for(agent)
    stub_completion("https://proxy.example.com", {})

    task.stub(:update_columns, ->(*) { raise ActiveRecord::StatementInvalid, "locked" }) do
      assert_equal "Hello", chat(agent, task)
    end
    assert_nil task.reload.last_agent_gateway_id
  end
end
