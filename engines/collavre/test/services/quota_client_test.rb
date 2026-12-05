require "test_helper"

class QuotaClientTest < ActiveSupport::TestCase
  test "CLI proxy quota raises a recoverable error instead of a final AI error reply" do
    client = Collavre::AiClient.new(vendor: "cli_proxy", model: "test", system_prompt: "", log_interactions: false)
    response = Faraday::Response.new(status: 400, body: { "error" => { "code" => "insufficient_quota" } })
    conversation = Object.new
    conversation.define_singleton_method(:with_provider_options) { |**_params| conversation }
    conversation.define_singleton_method(:after_message) { |&_callback| conversation }
    conversation.define_singleton_method(:complete) { raise RubyLLM::Error.new(response: response) }
    conversation.define_singleton_method(:messages) { [] }
    conversation.define_singleton_method(:tools) { [] }
    deltas = []
    client.stub(:build_conversation, conversation) do
      assert_raises(Collavre::Quota::ExceededError) { client.chat([]) { |delta| deltas << delta } }
    end
    assert_empty deltas
    assert client.last_handoff_failed?
  end

  test "ordinary provider billing quota keeps the existing error path" do
    client = Collavre::AiClient.new(vendor: "openai", model: "test", system_prompt: "", log_interactions: false)
    response = Faraday::Response.new(status: 429, body: { "error" => { "code" => "insufficient_quota" } })
    conversation = Object.new
    conversation.define_singleton_method(:with_provider_options) { |**_params| conversation }
    conversation.define_singleton_method(:after_message) { |&_callback| conversation }
    conversation.define_singleton_method(:complete) { raise RubyLLM::Error.new(response: response) }
    conversation.define_singleton_method(:messages) { [] }
    conversation.define_singleton_method(:tools) { [] }
    deltas = []
    client.stub(:build_conversation, conversation) { assert_nil client.chat([]) { |delta| deltas << delta } }
    assert_match "AI Error", deltas.join
  end

  test "Claude session cap through an OpenAI-compatible proxy vendor is recoverable" do
    client = Collavre::AiClient.new(vendor: "openai", model: "paperclip/claude_local/claude-opus-5-5",
                                    system_prompt: "", log_interactions: false)
    message = "Claude run failed: subtype=success: You've hit your 5-hour limit · resets 4:10am (Asia/Seoul)"
    response = Faraday::Response.new(status: 429, body: { "error" => { "code" => "rate_limit_exceeded", "message" => message } })
    conversation = Object.new
    conversation.define_singleton_method(:with_provider_options) { |**_params| conversation }
    conversation.define_singleton_method(:after_message) { |&_callback| conversation }
    conversation.define_singleton_method(:complete) { raise RubyLLM::RateLimitError.new(response: response) }
    conversation.define_singleton_method(:messages) { [] }
    conversation.define_singleton_method(:tools) { [] }
    deltas = []
    travel_to(Time.utc(2026, 12, 2, 16, 52)) do
      client.stub(:build_conversation, conversation) do
        error = assert_raises(Collavre::Quota::ExceededError) { client.chat([]) { |delta| deltas << delta } }
        assert_equal Time.utc(2026, 12, 2, 19, 10), error.reset_at
      end
    end
    assert_empty deltas
  end

  test "an interrupted agent gateway raises a resumable error instead of an AI error reply" do
    client = Collavre::AiClient.new(vendor: "cli_proxy", model: "test", system_prompt: "", log_interactions: false)
    conversation = Object.new
    conversation.define_singleton_method(:with_provider_options) { |**_params| conversation }
    conversation.define_singleton_method(:after_message) { |&_callback| conversation }
    conversation.define_singleton_method(:complete) do |&block|
      block.call(RubyLLM::Chunk.new(role: :assistant, content: "Partial"))
      begin
        raise Collavre::GatewayTunnel::Interrupted, "Gateway error: gateway shutting down"
      rescue Faraday::ConnectionFailed => e
        raise RubyLLM::ConnectionError, e.message
      end
    end
    conversation.define_singleton_method(:messages) { [] }
    conversation.define_singleton_method(:tools) { [] }
    deltas = []
    client.stub(:build_conversation, conversation) do
      error = assert_raises(Collavre::GatewayInterruptedError) { client.chat([]) { |delta| deltas << delta } }
      assert_equal "Gateway error: gateway shutting down", error.message
    end
    assert_equal [ "Partial" ], deltas
    assert_not client.last_handoff_failed?
  end

  test "an ordinary connection failure keeps the AI error reply" do
    client = Collavre::AiClient.new(vendor: "cli_proxy", model: "test", system_prompt: "", log_interactions: false)
    conversation = Object.new
    conversation.define_singleton_method(:with_provider_options) { |**_params| conversation }
    conversation.define_singleton_method(:after_message) { |&_callback| conversation }
    conversation.define_singleton_method(:complete) { raise RubyLLM::ConnectionError, "Connection refused" }
    conversation.define_singleton_method(:messages) { [] }
    conversation.define_singleton_method(:tools) { [] }
    deltas = []
    client.stub(:build_conversation, conversation) { assert_nil client.chat([]) { |delta| deltas << delta } }
    assert_match "AI Error", deltas.join
  end
end
