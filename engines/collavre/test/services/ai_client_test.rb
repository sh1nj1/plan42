# frozen_string_literal: true

require "test_helper"
require "ostruct"

class AiClientTest < ActiveSupport::TestCase
  class FakeConversation
    attr_reader :messages_added, :instructions_set, :headers_set, :headers_history
    attr_reader :after_tool_result_callback, :context_set

    def initialize(response_content: "final response")
      @response_content = response_content
      @messages_added = []
      @instructions_set = nil
      @headers_set = nil
      @headers_history = []
    end

    def with_instructions(instructions)
      @instructions_set = instructions
    end

    def with_headers(**headers)
      @headers_set = headers
      @headers_history << headers
      self
    end

    def with_tool(*)
    end

    def with_tools(*tools, replace: false, choice: nil, calls: nil)
      self
    end

    def before_tool_call(&block)
    end

    def after_tool_result(&block)
      @after_tool_result_callback = block
    end

    def with_context(context)
      @context_set = context
      self
    end

    def ask(prompt)
      OpenStruct.new(content: "Summary: #{prompt.truncate(50)}")
    end

    def add_message(role:, content:, attachments: [])
      if attachments.any?
        @messages_added << { "role" => role.to_s, "content" => content, "attachments" => RubyLLM::Attachment.wrap(attachments) }
      else
        @messages_added << { "role" => role.to_s, "parts" => [ { "text" => content } ] }
      end
    end

    def messages
      @messages_added.map do |message|
        RubyLLM::Message.new(role: message.fetch("role").to_sym,
                            content: message["content"] || message.dig("parts", 0, "text"),
                            attachments: message["attachments"])
      end
    end

    def after_message(&_callback)
      self
    end

    def tools
      []
    end

    def complete
      yield OpenStruct.new(content: "chunk") if block_given?
      OpenStruct.new(content: @response_content, tokens: RubyLLM::Tokens.new(input: 10, output: 20))
    end
  end

  # ... existing tests ...

  test "build_conversation does not set nil system prompt" do
    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: nil,
      llm_api_key: "api-key"
    )

    fake_chat = FakeConversation.new

    mock_context = Object.new
    mock_context.define_singleton_method(:chat) do |**kwargs|
      fake_chat
    end

    mock_config = Minitest::Mock.new
    mock_config.expect(:gemini_api_key=, nil, [ "api-key" ])
    mock_config.expect(:request_timeout=, 1800, [ 1800 ])

    context_stub = proc do |&block|
      block.call(mock_config) if block
      mock_context
    end

    RubyLLM.stub(:context, context_stub) do
      client.send(:build_conversation)
    end

    assert_nil fake_chat.instructions_set
    mock_config.verify
  end

  test "build_conversation sets system prompt when present" do
    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "Be helpful",
      llm_api_key: "api-key"
    )

    fake_chat = FakeConversation.new

    mock_context = Object.new
    mock_context.define_singleton_method(:chat) do |**kwargs|
      fake_chat
    end

    mock_config = Minitest::Mock.new
    mock_config.expect(:gemini_api_key=, nil, [ "api-key" ])
    mock_config.expect(:request_timeout=, 1800, [ 1800 ])

    context_stub = proc do |&block|
      block.call(mock_config) if block
      mock_context
    end

    RubyLLM.stub(:context, context_stub) do
      client.send(:build_conversation)
    end

    assert_equal "Be helpful", fake_chat.instructions_set
    mock_config.verify
  end

  test "caps a provider request by the remaining turn deadline" do
    remaining_seconds = 60.0
    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: nil,
      llm_api_key: "api-key",
      request_timeout_seconds: -> { remaining_seconds }
    )
    fake_chat = FakeConversation.new
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    context_config = RubyLLM.config.dup
    context_config.request_timeout = 1800

    context_stub = proc do |&block|
      block.call(context_config)
      mock_context
    end

    Collavre::SystemSetting.stub :llm_request_timeout_seconds, 1800 do
      RubyLLM.stub(:context, context_stub) { client.send(:build_conversation) }
    end

    assert_equal remaining_seconds, context_config.request_timeout,
                 "a silent request must time out no later than the turn deadline"
  end

  test "refreshes the request timeout after a tool consumes turn budget" do
    remaining_seconds = 60.0
    forced_checks = []
    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: nil,
      llm_api_key: "api-key",
      before_tool_call: ->(force) { forced_checks << force },
      request_timeout_seconds: -> { remaining_seconds }
    )
    fake_chat = FakeConversation.new
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    context_config = RubyLLM.config.dup
    mock_context.define_singleton_method(:config) { context_config }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    remaining_seconds = 20.0
    fake_chat.after_tool_result_callback.call("tool result")

    assert_equal [ true ], forced_checks
    assert_equal 20.0, context_config.request_timeout
    assert_same mock_context, fake_chat.context_set
  end

  test "refreshes timeout and rechecks lifecycle when an approval summary request fails" do
    remaining_seconds = 60.0
    forced_checks = []
    deadline_error = Collavre::TurnDeadlineError.new(60)
    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: nil,
      llm_api_key: "api-key",
      before_tool_call: lambda { |force|
        forced_checks << force
        raise deadline_error if forced_checks.size == 2
      },
      request_timeout_seconds: -> { remaining_seconds }
    )
    fake_chat = FakeConversation.new
    fake_chat.define_singleton_method(:ask) { |_prompt| raise Faraday::TimeoutError, "summary timed out" }
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    context_config = RubyLLM.config.dup
    mock_context.define_singleton_method(:config) { context_config }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      conversation = client.send(:build_conversation)
      client.instance_variable_set(:@conversation, conversation)
    end

    remaining_seconds = 5.0
    error = assert_raises(Collavre::TurnDeadlineError) { client.ask("Summarize the tool call") }

    assert_same deadline_error, error
    assert_equal [ true, true ], forced_checks,
                 "approval summaries must check both before the request and after a timeout"
    assert_equal 5.0, context_config.request_timeout
    assert_same mock_context, fake_chat.context_set
  end

  test "build_conversation supplies a placeholder key for a keyless local gateway" do
    # Local OpenAI-compatible gateways (Ollama / LM Studio) need no real key, but
    # RubyLLM raises ConfigurationError if openai_api_key is blank. We inject a
    # placeholder so the request proceeds; otherwise the call silently returns nil.
    client = AiClient.new(
      vendor: "openai",
      model: "gemma3",
      system_prompt: nil,
      llm_api_key: nil,
      gateway_url: "http://localhost:11434/v1"
    )

    fake_chat = FakeConversation.new
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }

    mock_config = Minitest::Mock.new
    mock_config.expect(:openai_api_key=, nil, [ "local-gateway" ])
    mock_config.expect(:openai_api_base=, nil, [ "http://localhost:11434/v1" ])
    mock_config.expect(:request_timeout=, 1800, [ 1800 ])

    context_stub = proc do |&block|
      block.call(mock_config) if block
      mock_context
    end

    Collavre::IntegrationSettings.stub(:fetch, nil) do
      RubyLLM.stub(:context, context_stub) do
        client.send(:build_conversation)
      end
    end

    assert mock_config.verify
  end

  test "vendor options normalize values and avoid duplicates" do
    AiClient.register_vendor_option("Test", " Test-Vendor ")
    AiClient.register_vendor_option("Duplicate", "TEST-VENDOR")
    AiClient.register_vendor_option("Built-in", " OpenAI ")

    assert_equal [ [ "Test", "test-vendor" ] ], AiClient.vendor_options.select { |_label, value| value == "test-vendor" }
    assert_equal [ [ "OpenAI", "openai" ] ], AiClient.vendor_options.select { |_label, value| value == "openai" }
  ensure
    AiClient.registered_vendor_options.reject! { |_label, value| value == "test-vendor" }
  end

  test "build_conversation normalizes vendor whitespace and case" do
    client = AiClient.new(
      vendor: " OpenAI ",
      model: "gpt-test",
      system_prompt: nil,
      llm_api_key: "agent-key",
      gateway_url: "https://gateway.example.test/v1"
    )
    fake_chat = FakeConversation.new
    chat_options = nil
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) do |**options|
      chat_options = options
      fake_chat
    end
    mock_config = Minitest::Mock.new
    mock_config.expect(:openai_api_key=, nil, [ "agent-key" ])
    mock_config.expect(:openai_api_base=, nil, [ "https://gateway.example.test/v1" ])
    mock_config.expect(:request_timeout=, 1800, [ 1800 ])

    RubyLLM.stub(:context, ->(&block) { block.call(mock_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_equal :openai, chat_options[:provider]
    assert mock_config.verify
  end

  test "OpenAI dispatch only falls back to the integration key for official endpoints" do
    endpoints = {
      nil => "shared-key",
      "https://api.openai.com/v1" => "shared-key",
      "https://API.OPENAI.COM/v1" => "shared-key",
      "https://api.openai.com:443/v1/" => "shared-key",
      "https://gateway.example.test/v1" => "local-gateway"
    }

    [ "openai", " OpenAI " ].each do |vendor|
      endpoints.each do |gateway_url, expected_key|
        [ nil, "agent-key" ].each do |agent_key|
          client = AiClient.new(vendor: vendor, model: "gpt-test", system_prompt: nil,
                                gateway_url: gateway_url, llm_api_key: agent_key)
          config = OpenStruct.new
          fake_chat = FakeConversation.new
          mock_context = Object.new
          mock_context.define_singleton_method(:chat) { |**| fake_chat }

          Collavre::IntegrationSettings.stub(:fetch, "shared-key") do
            RubyLLM.stub(:context, ->(&block) { block.call(config); mock_context }) do
              client.send(:build_conversation)
            end
          end

          assert_equal agent_key || expected_key, config.openai_api_key, "#{vendor}: #{gateway_url}"
          assert_equal gateway_url, config.openai_api_base if gateway_url
        end
      end
    end
  end

  test "build_conversation sets X-Session-Id header from creative and topic" do
    creative = OpenStruct.new(id: 42)
    comment = OpenStruct.new(topic_id: 7)

    fake_chat = build_conversation_with_context(creative: creative, comment: comment)

    assert_equal({ "X-Session-Id" => "creative_42_topic_7" }, fake_chat.headers_set)
  end

  test "build_conversation sets X-Session-Id header from top-level topic_id context" do
    creative = OpenStruct.new(id: 42)

    fake_chat = build_conversation_with_context(creative: creative, topic_id: 7)

    assert_equal({ "X-Session-Id" => "creative_42_topic_7" }, fake_chat.headers_set)
  end

  test "build_conversation omits X-Session-Id when topic is missing" do
    creative = OpenStruct.new(id: 42)
    comment = OpenStruct.new(topic_id: nil)

    fake_chat = build_conversation_with_context(creative: creative, comment: comment)

    assert_nil fake_chat.headers_set
  end

  test "build_conversation omits X-Session-Id when context is empty" do
    fake_chat = build_conversation_with_context

    assert_nil fake_chat.headers_set
  end

  test "persists prompt and response to ruby llm logs" do
    ActivityLog.delete_all
    conversation = FakeConversation.new(response_content: "full response")

    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |_delta| }
    end

    log_entry = ActivityLog.last
    assert_equal 1, ActivityLog.count
    assert_equal "llm_query", log_entry.activity

    log_data = log_entry.log
    assert_equal "google", log_data["vendor"]
    assert_equal "gemini-pro", log_data["model"]
    assert_equal conversation.messages.map(&:to_h).as_json, log_data["messages"]
    assert_equal [], log_data["tools"]
    assert_equal "full response", log_data["response_content"]
    assert_nil log_data["error_message"]
    assert_equal 10, log_data["input_tokens"]
    assert_equal 20, log_data["output_tokens"]
  end

  test "add_messages handles image parts with Content" do
    conversation = FakeConversation.new

    client = Collavre::AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    # Create a temporary file to simulate an image source
    tempfile = Tempfile.new([ "test", ".png" ])
    tempfile.write("\x89PNG\r\n\x1a\n") # PNG header
    tempfile.rewind

    messages = [
      { role: "user", parts: [ { text: "What is this?" }, { image: tempfile.path } ] }
    ]

    client.send(:add_messages, conversation, messages)

    assert_equal 1, conversation.messages_added.size
    msg = conversation.messages_added.first
    assert_equal "user", msg["role"]
    assert_equal "What is this?", msg["content"]
    assert_equal 1, msg["attachments"].size
  ensure
    tempfile&.close
    tempfile&.unlink
  end

  test "add_messages passes ActiveStorage blob as RubyLLM attachment" do
    conversation = FakeConversation.new

    client = Collavre::AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    # Create a real ActiveStorage blob
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("\x89PNG\r\n\x1a\n" + "\x00" * 100),
      filename: "test_image.png",
      content_type: "image/png"
    )

    messages = [
      { role: "user", parts: [ { text: "Describe this image" }, { image: blob } ] }
    ]

    client.send(:add_messages, conversation, messages)

    assert_equal 1, conversation.messages_added.size
    msg = conversation.messages_added.first
    assert_equal "user", msg["role"]

    content = msg["content"]
    assert_equal "Describe this image", content
    assert_equal 1, msg["attachments"].size

    attachment = msg["attachments"].first
    assert_instance_of RubyLLM::Attachment, attachment
    assert attachment.active_storage?, "Attachment should recognize ActiveStorage blob"
    assert_equal "image/png", attachment.mime_type
    assert attachment.image?, "Attachment should be recognized as image"

    # Verify the attachment can actually download content
    downloaded = attachment.content
    assert downloaded.present?, "Attachment content should be downloadable"
    assert downloaded.start_with?("\x89PNG".b), "Downloaded content should be PNG data"
  ensure
    blob&.purge
  end

  test "add_messages works with text-only parts unchanged" do
    conversation = FakeConversation.new

    client = Collavre::AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    messages = [
      { role: "user", parts: [ { text: "hello" } ] }
    ]

    client.send(:add_messages, conversation, messages)

    assert_equal 1, conversation.messages_added.size
    msg = conversation.messages_added.first
    assert_equal "user", msg["role"]
    assert_equal [ { "text" => "hello" } ], msg["parts"]
  end

  test "ask uses existing conversation for follow-up" do
    conversation = FakeConversation.new

    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    # Simulate a chat that sets up @conversation
    client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |_| }
    end

    # Now ask a follow-up using the same conversation
    result = client.ask("Summarize what this tool does")
    assert_includes result, "Summary:"
    assert_includes result, "Summarize what this tool does"
  end

  test "ask returns nil when no conversation exists" do
    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    result = client.ask("test")
    assert_nil result
  end

  test "ask returns nil on error" do
    conversation = FakeConversation.new
    def conversation.ask(_prompt)
      raise StandardError, "API error"
    end

    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |_| }
    end

    result = client.ask("test")
    assert_nil result
  end

  test "build_conversation routes a reverse gateway through the tunnel adapter" do
    owner = users(:two)
    gateway = Collavre::AgentGateway.create!(
      owner: owner, name: "Tunnel client proxy", connection_mode: :reverse,
      admin_key: "admin", completion_key: "completion-secret"
    )
    agent = Collavre::User.create!(
      name: "Tunnel client agent", email: "tunnel-client-agent@ai.local", password: SecureRandom.hex(24),
      system_prompt: "Help", llm_vendor: "cli_proxy", llm_model: "paperclip/claude_local",
      created_by_id: owner.id, agent_gateway: gateway
    )
    client = AiClient.new(vendor: "cli_proxy", model: agent.llm_model, system_prompt: nil,
                          context: { user: agent, creative: OpenStruct.new(id: 42), topic_id: 7 })
    context_config = RubyLLM.config.dup
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| FakeConversation.new }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_equal "http://agent-gateway-#{gateway.id}.tunnel.invalid/v1", context_config.openai_api_base
    assert_equal Collavre::GatewayTunnel::FaradayAdapter, context_config.faraday_adapter
  end

  test "build_conversation uses the selected CLI Proxy gateway and workspace identity" do
    owner = users(:two)
    workspace_user = users(:three)
    gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "AI client proxy",
      base_url: "https://proxy.example.com",
      admin_key: "admin",
      completion_key: "completion-secret",
      identity_secret: "identity-secret" * 3,
      workspace_mode: :per_user
    )
    agent = Collavre::User.create!(
      name: "CLI client agent",
      email: "cli-client-agent@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/claude_local",
      created_by_id: owner.id,
      agent_gateway: gateway
    )
    client = AiClient.new(
      vendor: "cli_proxy",
      model: agent.llm_model,
      system_prompt: nil,
      context: {
        user: agent,
        workspace_user: workspace_user,
        creative: OpenStruct.new(id: 42),
        topic_id: 7
      }
    )
    fake_chat = FakeConversation.new
    context_config = RubyLLM.config.dup
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) do |model:, provider:, assume_model_exists:, protocol:|
      raise "wrong model" unless model == "paperclip/claude_local"
      raise "wrong provider" unless provider == :openai && assume_model_exists
      raise "wrong protocol" unless protocol == :chat_completions

      fake_chat
    end

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_equal "completion-secret", context_config.openai_api_key
    assert_equal "https://proxy.example.com/v1", context_config.openai_api_base
    assert_equal Collavre::CliProxy::SafeNetHttpAdapter, context_config.faraday_adapter
    assert_equal "user-#{workspace_user.id}", fake_chat.headers_set.fetch("X-CLI-Proxy-User-ID")
    assert_equal "agent-#{agent.id}", fake_chat.headers_set.fetch("X-CLI-Proxy-Workspace-ID")
    assert fake_chat.headers_set.fetch("X-CLI-Proxy-Identity-Signature").present?
    assert_equal "creative_42_topic_7", fake_chat.headers_set.fetch("X-Session-Id")

    initial_signature = fake_chat.headers_set.fetch("X-CLI-Proxy-Identity-Signature")
    Time.stub(:current, Time.current + 10.minutes) do
      fake_chat.after_tool_result_callback.call("tool result")
    end

    assert_equal "creative_42_topic_7", fake_chat.headers_set.fetch("X-Session-Id")
    refute_equal initial_signature, fake_chat.headers_set.fetch("X-CLI-Proxy-Identity-Signature")
    assert_equal 2, fake_chat.headers_history.size
  end

  test "build_conversation uses the gateway selected during locked workspace resolution" do
    owner = users(:two)
    original_gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "Original AI client proxy",
      base_url: "https://old-proxy.example.com",
      admin_key: "old-admin",
      completion_key: "old-completion",
      identity_secret: "o" * 32,
      workspace_mode: :per_user
    )
    replacement_gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "Replacement AI client proxy",
      base_url: "https://new-proxy.example.com",
      admin_key: "new-admin",
      completion_key: "new-completion",
      identity_secret: "n" * 32,
      workspace_mode: :per_user
    )
    agent = Collavre::User.create!(
      name: "Reassigned CLI client agent",
      email: "reassigned-cli-client-agent@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/claude_local",
      created_by_id: owner.id,
      agent_gateway: original_gateway
    )
    assert_equal original_gateway, agent.agent_gateway
    Collavre::User.where(id: agent.id).update_all(agent_gateway_id: replacement_gateway.id)

    client = AiClient.new(
      vendor: "cli_proxy",
      model: agent.llm_model,
      system_prompt: nil,
      context: { user: agent, workspace_user: owner }
    )
    fake_chat = FakeConversation.new
    context_config = RubyLLM.config.dup
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_equal "new-completion", context_config.openai_api_key
    assert_equal "https://new-proxy.example.com/v1", context_config.openai_api_base
    assert_equal replacement_gateway,
      Collavre::AgentWorkspace.find_by!(agent: agent).agent_gateway
    assert_empty Collavre::AgentWorkspace.where(agent: agent, agent_gateway: original_gateway)
  end

  test "build_conversation does not use an AI comment author as the workspace principal" do
    owner = users(:two)
    upstream_agent = users(:ai_bot)
    gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "A2A principal gateway",
      base_url: "https://proxy.example.com",
      admin_key: "admin",
      completion_key: "completion-secret",
      identity_secret: "identity-secret" * 3,
      workspace_mode: :per_user
    )
    agent = Collavre::User.create!(
      name: "A2A CLI client agent",
      email: "a2a-cli-client-agent@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/claude_local",
      created_by_id: owner.id,
      agent_gateway: gateway
    )
    client = AiClient.new(
      vendor: "cli_proxy",
      model: agent.llm_model,
      system_prompt: nil,
      context: { user: agent, comment: OpenStruct.new(user: upstream_agent) }
    )
    fake_chat = FakeConversation.new
    context_config = RubyLLM.config.dup
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_equal "user-#{owner.id}", fake_chat.headers_set.fetch("X-CLI-Proxy-User-ID")
    assert_not_equal "user-#{upstream_agent.id}", fake_chat.headers_set.fetch("X-CLI-Proxy-User-ID")
  end

  test "build_conversation rejects an explicitly unverified per-user workspace principal" do
    owner = users(:two)
    gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "Unverified A2A principal gateway",
      base_url: "https://proxy.example.com",
      admin_key: "admin",
      completion_key: "completion-secret",
      identity_secret: "identity-secret" * 3,
      workspace_mode: :per_user
    )
    agent = Collavre::User.create!(
      name: "Unverified A2A CLI client agent",
      email: "unverified-a2a-cli-client-agent@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/claude_local",
      created_by_id: owner.id,
      agent_gateway: gateway
    )
    client = AiClient.new(
      vendor: "cli_proxy",
      model: agent.llm_model,
      system_prompt: nil,
      context: { user: agent, workspace_user: nil }
    )

    error = assert_raises(ArgumentError) { client.send(:build_conversation) }
    assert_equal "CLI Proxy per-user workspace requires a verified human principal", error.message
  end

  test "system-admin CLI Proxy gateways retain the default HTTP adapter" do
    owner = users(:one)
    gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "Admin internal proxy",
      base_url: "http://127.0.0.1:3456",
      admin_key: "admin",
      completion_key: "completion-secret"
    )
    agent = Collavre::User.create!(
      name: "Admin CLI client agent",
      email: "admin-cli-client-agent@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/claude_local",
      created_by_id: owner.id,
      agent_gateway: gateway
    )
    client = AiClient.new(vendor: "cli_proxy", model: agent.llm_model, system_prompt: nil, context: { user: agent })
    fake_chat = FakeConversation.new
    context_config = RubyLLM.config.dup
    original_adapter = context_config.faraday_adapter
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_equal "http://127.0.0.1:3456/v1", context_config.openai_api_base
    assert_equal original_adapter, context_config.faraday_adapter
  end

  test "desktop loopback CLI Proxy gateways retain the default HTTP adapter after owner demotion" do
    owner = users(:two)
    owner.update!(system_admin: true)
    gateway = Collavre::AgentGateway.create!(
      owner: owner,
      name: "Demoted owner desktop proxy",
      base_url: "http://127.0.0.1:3456",
      admin_key: "admin",
      completion_key: "completion-secret",
      desktop_managed: true
    )
    agent = Collavre::User.create!(
      name: "Desktop CLI client agent",
      email: "desktop-cli-client-agent@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/claude_local",
      created_by_id: owner.id,
      agent_gateway: gateway
    )
    owner.update!(system_admin: false)
    client = AiClient.new(vendor: "cli_proxy", model: agent.llm_model, system_prompt: nil, context: { user: agent })
    fake_chat = FakeConversation.new
    context_config = RubyLLM.config.dup
    original_adapter = context_config.faraday_adapter
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }

    RubyLLM.stub(:context, ->(&block) { block.call(context_config); mock_context }) do
      client.send(:build_conversation)
    end

    assert_not_predicate gateway.owner.reload, :system_admin?
    assert_equal "http://127.0.0.1:3456/v1", context_config.openai_api_base
    assert_equal original_adapter, context_config.faraday_adapter
  end

  private

  def build_conversation_with_context(context_hash = {})
    client = AiClient.new(vendor: "google", model: "gemini-pro",
                          system_prompt: nil, llm_api_key: "api-key",
                          context: context_hash.presence || {})
    fake_chat = FakeConversation.new
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**_kwargs| fake_chat }
    context_stub = proc do |&block|
      block.call(OpenStruct.new) if block
      mock_context
    end
    RubyLLM.stub(:context, context_stub) { client.send(:build_conversation) }
    fake_chat
  end

  public

  test "logs error details when chat fails" do
    ActivityLog.delete_all
    conversation = FakeConversation.new
    def conversation.complete
      raise StandardError, "boom"
    end

    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    result = client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
    end

    assert_nil result

    log_entry = ActivityLog.last
    assert_equal 1, ActivityLog.count
    assert_equal "[StandardError] boom", log_entry.log["error_message"]
    assert_nil log_entry.log["response_content"]
  end

  test "does not log raw error message to app log when log_interactions is false" do
    # An LLM error message can echo sensitive request content. It must not leak to
    # Rails.logger when log_interactions is false — only the error class may log.
    draft = "my-secret-unsubmitted-draft-xyzzy"
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      raise StandardError, "Gemini 400: bad request for input '#{draft}'"
    end

    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key",
      log_interactions: false
    )

    logged = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:error) { |msg| logged << msg.to_s }
    fake_logger.define_singleton_method(:warn) { |msg| logged << msg.to_s }
    fake_logger.define_singleton_method(:debug) { |*_| }

    Rails.stub(:logger, fake_logger) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: draft } ] } ])
      end
    end

    joined = logged.join("\n")
    assert_not_includes joined, draft, "draft text leaked to app log on error path"
    assert(logged.any? { |m| m.include?("StandardError") }, "error class should still be logged")
  end

  test "surfaces provider error response body when RubyLLM masks the reason" do
    # RubyLLM raises BadRequestError with the generic "Invalid request" fallback
    # when the provider's 400 body isn't in OpenAI's {error:{message}} shape (e.g.
    # OpenAI-compatible gateways like Cerebras). The real reason lives only on the
    # raw HTTP response; the client must surface its status + body to the app log.
    raw_body = { "detail" => "tools[0].function.parameters: invalid schema" }.to_json
    response = OpenStruct.new(status: 400, body: raw_body)
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      raise RubyLLM::BadRequestError.new("Invalid request - please check your input", response: response)
    end

    client = AiClient.new(
      vendor: "openai", model: "gpt-oss-120b", system_prompt: "system", llm_api_key: "api-key"
    )

    logged = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:error) { |msg| logged << msg.to_s }
    fake_logger.define_singleton_method(:debug) { |*_| }
    # Debug logging (development) surfaces the full body; production is asserted below.
    fake_logger.define_singleton_method(:debug?) { true }

    Rails.stub(:logger, fake_logger) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: "hi" } ] } ])
      end
    end

    joined = logged.join("\n")
    assert_includes joined, "status=400"
    assert_includes joined, "tools[0].function.parameters: invalid schema"
  end

  test "suppresses provider error body at INFO but records status and size" do
    # A 400 body can echo the offending prompt/tool arguments. At INFO (production)
    # the raw body must not reach centralized app logs; only the status and body
    # size are recorded so the rejection is still traceable without leaking content.
    secret = "user-prompt-should-not-leak-to-prod-logs"
    raw_body = { "detail" => secret }.to_json
    response = OpenStruct.new(status: 400, body: raw_body)
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      raise RubyLLM::BadRequestError.new("Invalid request - please check your input", response: response)
    end

    client = AiClient.new(
      vendor: "openai", model: "gpt-oss-120b", system_prompt: "system", llm_api_key: "api-key"
    )

    logged = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:error) { |msg| logged << msg.to_s }
    fake_logger.define_singleton_method(:debug) { |*_| }
    fake_logger.define_singleton_method(:debug?) { false }

    Rails.stub(:logger, fake_logger) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: "hi" } ] } ])
      end
    end

    joined = logged.join("\n")
    assert_includes joined, "status=400", "status must still be recorded at INFO"
    assert_includes joined, "body_size=#{raw_body.bytesize}B", "body size must be recorded at INFO"
    assert_not_includes joined, secret, "raw provider body leaked to app log at INFO"
  end

  test "reinterprets ASCII-8BIT provider error body as UTF-8 so non-ASCII is readable" do
    # Provider error bodies arrive tagged ASCII-8BIT even when the bytes are valid
    # UTF-8; without reinterpretation the transcode into the UTF-8 log fails (the
    # original "log writing failed" symptom) and Korean/other text is unreadable.
    binary_body = "잘못된 요청".dup.force_encoding("ASCII-8BIT")
    response = OpenStruct.new(status: 400, body: binary_body)
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      raise RubyLLM::BadRequestError.new("Invalid request - please check your input", response: response)
    end

    client = AiClient.new(
      vendor: "openai", model: "gpt-oss-120b", system_prompt: "system", llm_api_key: "api-key"
    )

    logged = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:error) { |msg| logged << msg.to_s }
    fake_logger.define_singleton_method(:debug) { |*_| }
    fake_logger.define_singleton_method(:debug?) { true }

    Rails.stub(:logger, fake_logger) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: "hi" } ] } ])
      end
    end

    assert(logged.any? { |m| m.include?("잘못된 요청") }, "Korean error body should be logged readably")
  end

  test "does not surface provider error response body when log_interactions is false" do
    # A 400 validation body can echo the offending input, so the response-body log
    # is gated by log_interactions just like the error-message log.
    secret = "unsubmitted-draft-qwerty"
    response = OpenStruct.new(status: 400, body: { "input" => secret }.to_json)
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      raise RubyLLM::BadRequestError.new("Invalid request - please check your input", response: response)
    end

    client = AiClient.new(
      vendor: "openai", model: "gpt-oss-120b", system_prompt: "system",
      llm_api_key: "api-key", log_interactions: false
    )

    logged = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:error) { |msg| logged << msg.to_s }
    fake_logger.define_singleton_method(:debug) { |*_| }

    Rails.stub(:logger, fake_logger) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: secret } ] } ])
      end
    end

    assert_not_includes logged.join("\n"), secret, "response body leaked despite log_interactions:false"
  end

  test "response-body logging never breaks the error path when the response is malformed" do
    # log_error_response is a diagnostic helper on the failure path, so a malformed
    # response object must never turn a provider error into a crash. A response that
    # raises while its body is read exercises the defensive rescue: the AI error is
    # still surfaced to the caller and only a debug breadcrumb is left behind.
    response = Object.new
    response.define_singleton_method(:status) { 400 }
    response.define_singleton_method(:body) { raise "cannot read body" }
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      raise RubyLLM::BadRequestError.new("Invalid request - please check your input", response: response)
    end

    client = AiClient.new(
      vendor: "openai", model: "gpt-oss-120b", system_prompt: "system", llm_api_key: "api-key"
    )

    errors = []
    debugs = []
    fake_logger = Object.new
    fake_logger.define_singleton_method(:error) { |msg| errors << msg.to_s }
    fake_logger.define_singleton_method(:debug) { |*args| debugs << args.join }
    fake_logger.define_singleton_method(:debug?) { true }

    yielded = +""
    Rails.stub(:logger, fake_logger) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: "hi" } ] } ]) { |delta| yielded << delta }
      end
    end

    assert_includes yielded, "AI Error", "caller must still receive the error despite the malformed response"
    assert(debugs.any? { |m| m.include?("log_error_response failed") },
           "the defensive rescue should leave a debug breadcrumb")
  end

  test "yields whitespace-only deltas instead of dropping them" do
    # Providers routinely emit a paragraph break as a chunk of its own. "\n\n" is
    # blank? == true, so skipping blank deltas deletes it — and since the delta is
    # then never yielded either, AiAgentService (which persists only what it was
    # yielded, via ResponseStreamer) writes the reply to the database with its
    # paragraphs glued together. Empty deltas — role-only and tool-call chunks
    # carry no content — must still be skipped.
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&block|
      [ "First.", "\n\n", "Second.", "" ].each { |d| block.call(OpenStruct.new(content: d)) }
      block.call(OpenStruct.new(content: nil))
      OpenStruct.new(content: nil)
    end

    client = AiClient.new(
      vendor: "google",
      model: "gemini-pro",
      system_prompt: "system",
      llm_api_key: "api-key"
    )

    yielded = []
    result = client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |delta| yielded << delta }
    end

    assert_equal [ "First.", "\n\n", "Second." ], yielded
    assert_equal "First.\n\nSecond.", result
  end

  # #chat swallows a provider error: it streams "⚠️ AI Error" to the user and
  # returns nil, which an ordinary empty answer also returns. Orchestration::
  # DeliveryRecord needs the two apart — a turn that handed the provider
  # nothing delivered nothing, and the dispatches it discarded on the strength
  # of "the agent has read that comment" have to come back.
  test "records a handoff failure when the request errors before any content" do
    conversation = FakeConversation.new
    def conversation.complete
      raise StandardError, "connection refused"
    end

    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    result = client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
    end

    assert_nil result, "premise: the caught error is indistinguishable from an empty answer by return value"
    assert_predicate client, :last_handoff_failed?
  end

  # Control, and the boundary: an error *after* deltas have streamed is not a
  # failed handoff. The provider had the payload and answered part of it, which
  # the product surfaces as a truncated reply — the agent did read the comments
  # that turn swallowed.
  test "does not record a handoff failure when the error came after content streamed" do
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: "half an answer"))
      raise StandardError, "stream closed"
    end

    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    yielded = +""
    client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |delta| yielded << delta }
    end

    assert_includes yielded, "half an answer", "premise: the provider did answer, partially"
    assert_not client.last_handoff_failed?
  end

  # Control against the flag latching: an ordinary chat leaves it false, and so
  # does an empty-but-successful one, which returns nil for a different reason.
  test "does not record a handoff failure on a chat that reached the provider" do
    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    client.stub(:build_conversation, FakeConversation.new) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
    end
    assert_not client.last_handoff_failed?

    empty = FakeConversation.new
    empty.define_singleton_method(:complete) { |&_block| OpenStruct.new(content: "") }
    client.stub(:build_conversation, empty) do
      assert_nil client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
    end
    assert_not client.last_handoff_failed?,
               "an empty answer is an answer; the provider had the payload"
  end

  # The other half of the same question, asked positively. #last_handoff_failed?
  # is only ever set from a rescue, so it cannot answer for a chat that raised
  # past it — which is what a user pressing Stop mid-answer does. What the
  # cancelled turn needs to know is whether the provider got the payload.
  test "records the handoff once content has streamed" do
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: "half an answer"))
      raise Collavre::CancelledError
    end

    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    assert_raises(Collavre::CancelledError) do
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |_delta| nil }
      end
    end

    assert_predicate client, :handed_off?
  end

  # Deltas are not the only way an answer arrives: a provider that returns its
  # whole reply at once yields nothing at all, and that turn handed over just as
  # much. The delta branch alone would read it as never having reached anybody.
  test "records the handoff for an answer that arrived without deltas" do
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&_block|
      OpenStruct.new(content: "the whole answer")
    end

    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    result = client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
    end

    assert_equal "the whole answer", result, "premise: nothing streamed, and yet it answered"
    assert_predicate client, :handed_off?
  end

  # Control: nothing streamed means nothing was handed over — the same boundary
  # #last_handoff_failed? draws — and the answer belongs to this chat alone, not
  # to the one before it.
  test "records no handoff for a chat that streamed nothing" do
    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    client.stub(:build_conversation, FakeConversation.new) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
    end
    assert_predicate client, :handed_off?, "premise: the chat before it did stream"

    silent = FakeConversation.new
    silent.define_singleton_method(:complete) do |&_block|
      raise Collavre::CancelledError
    end
    assert_raises(Collavre::CancelledError) do
      client.stub(:build_conversation, silent) do
        client.chat([ { role: "user", parts: [ { text: "hello" } ] } ])
      end
    end

    assert_not client.handed_off?
  end

  # A delta of exactly "\n\n" is content — the delta branch says so in as many
  # words, and skips only truly *empty* chunks for that reason. The rescue below
  # it classified with `blank?`, which is true of that same delta, so a stream
  # broken after a paragraph break recorded the handoff *and* its failure. Task#
  # ended_undelivered? reads the failure first, so every comment that turn
  # swallowed is dispatched again although the provider had them.
  test "does not record a handoff failure when the error came after a whitespace-only delta" do
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: "\n\n"))
      raise StandardError, "stream closed"
    end

    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    yielded = []
    client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |delta| yielded << delta }
    end

    assert_equal "\n\n", yielded.first, "premise: the provider streamed, and the delta reached the caller"
    assert_predicate client, :handed_off?, "premise: the payload got there"
    assert_not client.last_handoff_failed?
  end

  # A tool-call chunk carries no content — the delta branch says so, and skips
  # it — but a conversation that reached its tools has had the payload and has
  # already done things with it: this product's tools write creatives and post
  # comments. Classifying that turn as a failed handoff re-dispatches every
  # comment it swallowed, and the restored turn runs those tools again.
  test "does not record a handoff failure when the error came after a content-less chunk" do
    conversation = FakeConversation.new
    conversation.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      raise StandardError, "stream closed"
    end

    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
    )

    yielded = []
    client.stub(:build_conversation, conversation) do
      client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |delta| yielded << delta }
    end

    assert_equal 1, yielded.size, "premise: the chunk carried no content, so only the error notice reached the caller"
    assert_match(/AI Error/, yielded.first)
    assert_predicate client, :handed_off?, "premise: the provider answered — with a chunk that is not text"
    assert_not client.last_handoff_failed?
  end

  # The invariant Task#ended_undelivered? is written on: the two records are one
  # boundary asked twice, so no ending can carry both. It reads the failure
  # first precisely because it cannot ask which of two contradictory records is
  # the true one — that has to be impossible here rather than resolved there.
  test "records the handoff and its failure as one boundary asked two ways" do
    [ [ "nothing", [] ], [ "a content-less chunk", [ nil ] ],
      [ "a paragraph break", [ "\n\n" ] ], [ "an answer", [ "half an answer" ] ] ].each do |what, streamed|
      conversation = FakeConversation.new
      conversation.define_singleton_method(:complete) do |&block|
        streamed.each { |content| block.call(OpenStruct.new(content: content)) }
        raise StandardError, "stream closed"
      end

      client = AiClient.new(
        vendor: "google", model: "gemini-pro", system_prompt: "system", llm_api_key: "api-key"
      )
      client.stub(:build_conversation, conversation) do
        client.chat([ { role: "user", parts: [ { text: "hello" } ] } ]) { |_delta| nil }
      end

      assert_equal !client.handed_off?, client.last_handoff_failed?,
                   "a stream that broke after #{what} must answer the same question the same way"
    end
  end

  # A tool-only turn never reaches the caller's streaming block: tool-call
  # chunks carry no content, and #chat skips empty deltas above the yield —
  # so the terminal-status/deadline check AiAgentService runs there never
  # runs. RubyLLM fires before_tool_call before every tool execution on every
  # iteration of the request->tools->request loop, so that boundary is the
  # one a tool-only turn is guaranteed to keep crossing. The injected check
  # runs there, ahead of the approval gate: a turn that already ended must
  # end, not park itself as pending approval for a tool it will never run.
  test "runs the injected before_tool_call check ahead of the approval gate" do
    order = []
    forced = []
    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system",
      llm_api_key: "api-key",
      before_tool_call: lambda { |force|
        forced << force
        order << :cancellation_check
      }
    )
    client.define_singleton_method(:check_tool_approval!) { |_tool_call| order << :approval_gate }

    fake_chat = FakeConversation.new
    tool_boundary = nil
    fake_chat.define_singleton_method(:before_tool_call) { |&block| tool_boundary = block }
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      tool_boundary.call(OpenStruct.new(name: "creative_read", arguments: {}))
      OpenStruct.new(content: "done", tokens: RubyLLM::Tokens.new(input: 1, output: 1))
    end

    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    context_stub = proc { |&block| block&.call(OpenStruct.new); mock_context }

    RubyLLM.stub(:context, context_stub) do
      client.chat([ { role: "user", parts: [ { text: "go" } ] } ]) { |_delta| nil }
    end

    assert_equal [ :cancellation_check, :approval_gate ], order
    assert_equal [ true ], forced,
                 "the approval boundary must bypass the lifecycle throttle"
  end

  # The check ending the turn must leave #chat as the cancellation it is.
  # The StandardError rescue would rewrite it into an "⚠️ AI Error" delta and
  # end the turn normally — keeping the worker for the rest of the loop the
  # check was meant to stop.
  test "cancellation raised at the tool-call boundary propagates out of chat" do
    client = AiClient.new(
      vendor: "google", model: "gemini-pro", system_prompt: "system",
      llm_api_key: "api-key",
      before_tool_call: ->(_force) { raise Collavre::TurnDeadlineError.new(3600) }
    )

    fake_chat = FakeConversation.new
    tool_boundary = nil
    fake_chat.define_singleton_method(:before_tool_call) { |&block| tool_boundary = block }
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      tool_boundary.call(OpenStruct.new(name: "creative_read", arguments: {}))
    end

    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    context_stub = proc { |&block| block&.call(OpenStruct.new); mock_context }

    yielded = []
    error = assert_raises(Collavre::TurnDeadlineError) do
      RubyLLM.stub(:context, context_stub) do
        client.chat([ { role: "user", parts: [ { text: "go" } ] } ]) { |delta| yielded << delta }
      end
    end
    assert_equal 3600, error.deadline_seconds

    assert_empty yielded, "the cancellation must not be rewritten into an error delta"
    assert_predicate client, :handed_off?,
      "premise: the tool-call chunk arrived, so the provider has the payload — the ending must read delivered"
  end
  def tool_loop_client(log_interactions: true)
    client = AiClient.new(vendor: "google", model: "gemini-pro", system_prompt: "system",
      llm_api_key: "api-key", log_interactions: log_interactions)
    client.define_singleton_method(:check_tool_approval!) { |_tool_call| }
    fake_chat = FakeConversation.new
    callbacks = {}
    fake_chat.define_singleton_method(:before_tool_call) { |&block| callbacks[:call] = block }
    fake_chat.define_singleton_method(:after_tool_result) { |&block| callbacks[:result] = block }
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    [ client, fake_chat, callbacks, proc { |&block| block&.call(OpenStruct.new); mock_context } ]
  end

  def run_tool_loop(client, context_stub)
    RubyLLM.stub(:context, context_stub) do
      client.chat([ { role: "user", parts: [ { text: "go" } ] } ]) { |_delta| nil }
    end
  end

  test "records each tool call in the execution of its LLM usage" do
    client, fake_chat, callbacks, context_stub = tool_loop_client
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      callbacks[:call].call(OpenStruct.new(name: "creative_read", arguments: { "secret" => "not stored" }))
      callbacks[:result].call({ ok: "result not stored" })
      callbacks[:call].call(OpenStruct.new(name: "cron_list", arguments: {}))
      callbacks[:result].call({ error: "Creative not found" })
      OpenStruct.new(content: "done", tokens: RubyLLM::Tokens.new(input: 1, output: 1))
    end

    assert_equal "done", run_tool_loop(client, context_stub)

    rows = Collavre::ToolUsage.order(:id).to_a
    assert_equal [ [ "creative_read", true ], [ "cron_list", false ] ], rows.map { |row| [ row.tool_name, row.succeeded ] }
    assert_equal [ Collavre::LlmUsage.sole.execution_id ], rows.map(&:execution_id).uniq
    assert_equal [ "internal" ], rows.map(&:source).uniq
    assert rows.all? { |row| row.duration_ms >= 0 }
    refute_includes rows.map(&:attributes).to_json, "not stored"
  end

  test "records the target and wrapped outcome of an internal meta tool execution" do
    client, fake_chat, callbacks, context_stub = tool_loop_client
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      callbacks[:call].call(RubyLLM::ToolCall.new(id: "wrapped", name: "meta_tool",
        arguments: { "action" => "call", "tool_name" => "cron_list" }))
      callbacks[:result].call({ tool: { name: "cron_list" }, result: { error: "Creative not found" } })
      OpenStruct.new(content: "done", tokens: RubyLLM::Tokens.new(input: 1, output: 1))
    end

    assert_equal "done", run_tool_loop(client, context_stub)
    row = Collavre::ToolUsage.sole
    assert_equal [ "internal", "cron_list", false ], [ row.source, row.tool_name, row.succeeded ]
  end

  test "a tool that raises is recorded as failed and a call parked for approval is not recorded" do
    client, fake_chat, callbacks, context_stub = tool_loop_client
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      callbacks[:call].call(OpenStruct.new(name: "creative_read", arguments: {}))
      raise "tool exploded"
    end
    run_tool_loop(client, context_stub)
    assert_equal [ [ "creative_read", false ] ], Collavre::ToolUsage.pluck(:tool_name, :succeeded)

    client.define_singleton_method(:check_tool_approval!) { |_tool_call| raise ArgumentError, "parked" }
    run_tool_loop(client, context_stub)
    assert_equal 1, Collavre::ToolUsage.count
  end

  test "RubyLLM keeps every after_tool_result callback instead of replacing earlier ones" do
    chat = RubyLLM::Chat.allocate
    chat.instance_variable_set(:@callbacks, Hash.new { |callbacks, name| callbacks[name] = [] })
    chat.instance_variable_set(:@on, {})
    fired = []
    chat.after_tool_result { |result| fired << [ :first, result ] }
    chat.after_tool_result { |result| fired << [ :second, result ] }

    chat.send(:run_callbacks, :after_tool_result, "r")

    assert_equal [ [ :first, "r" ], [ :second, "r" ] ], fired
  end

  test "records every tool call when the turn deadline boundary refresh is also installed" do
    forced_checks = []
    client = AiClient.new(vendor: "google", model: "gemini-pro", system_prompt: "system",
      llm_api_key: "api-key", before_tool_call: ->(force) { forced_checks << force },
      request_timeout_seconds: -> { 60.0 })
    client.define_singleton_method(:check_tool_approval!) { |_tool_call| }
    fake_chat = FakeConversation.new
    on_call = nil
    after_results = []
    fake_chat.define_singleton_method(:before_tool_call) { |&block| on_call = block }
    fake_chat.define_singleton_method(:after_tool_result) { |&block| after_results << block }
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      on_call.call(OpenStruct.new(name: "creative_read", arguments: {}))
      after_results.each { |callback| callback.call({ ok: true }) }
      on_call.call(OpenStruct.new(name: "cron_list", arguments: {}))
      after_results.each { |callback| callback.call({ ok: true }) }
      OpenStruct.new(content: "done", tokens: RubyLLM::Tokens.new(input: 1, output: 1))
    end
    mock_context = Object.new
    mock_context.define_singleton_method(:chat) { |**| fake_chat }
    context_config = RubyLLM.config.dup
    mock_context.define_singleton_method(:config) { context_config }

    assert_equal "done", run_tool_loop(client, ->(&block) { block&.call(context_config); mock_context })

    assert_equal 2, after_results.size
    assert_equal [ [ "creative_read", true ], [ "cron_list", true ] ],
      Collavre::ToolUsage.order(:id).pluck(:tool_name, :succeeded)
    assert_operator forced_checks.size, :>=, 2
  end

  test "tool usage is skipped without interaction logging and its failures never break chat" do
    client, fake_chat, callbacks, context_stub = tool_loop_client(log_interactions: false)
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      callbacks[:call].call(OpenStruct.new(name: "creative_read", arguments: {}))
      callbacks[:result].call("ok")
      OpenStruct.new(content: "done", tokens: RubyLLM::Tokens.new(input: 1, output: 1))
    end
    assert_equal "done", run_tool_loop(client, context_stub)
    assert_equal 0, Collavre::ToolUsage.count

    client, fake_chat, callbacks, context_stub = tool_loop_client
    fake_chat.define_singleton_method(:complete) do |&block|
      block.call(OpenStruct.new(content: nil))
      callbacks[:call].call(OpenStruct.new(name: "creative_read", arguments: {}))
      callbacks[:result].call("ok")
      OpenStruct.new(content: "done", tokens: RubyLLM::Tokens.new(input: 1, output: 1))
    end
    Collavre::ToolUsage::Recorder.stub(:new, ->(**) { raise "db down" }) do
      assert_equal "done", run_tool_loop(client, context_stub)
    end
    assert_equal 0, Collavre::ToolUsage.count
  end
  test "summary generation clears real RubyLLM tools before requesting the response" do
    client = Collavre::AiClient.new(vendor: "openai", model: "gpt-4.1", system_prompt: nil, llm_api_key: "test", log_interactions: false)
    chat = client.send(:build_conversation, [ "meta_tool" ])
    client.instance_variable_set(:@conversation, chat)
    refute_empty chat.tools
    response = RubyLLM::Message.new(role: :assistant, content: "Summary")
    chat.stub(:provider_completion, ->(**_options, &_) { response }) do
      assert_equal "Summary", client.ask("Summarize")
    end
    assert_empty chat.tools
  end
  test "approval summary closes pending calls temporarily without executing or changing the saved conversation" do
    client = Collavre::AiClient.new(vendor: "openai", model: "gpt-4.1", system_prompt: nil, llm_api_key: "test")
    chat = client.send(:build_conversation, [ "meta_tool" ])
    client.instance_variable_set(:@conversation, chat)
    chat.add_message(role: :user, content: "Update the creative")
    calls = %w[completed pending skipped].to_h do |id|
      [ id, RubyLLM::ToolCall.new(id: id, name: "meta_tool", arguments: { action: id }) ]
    end
    chat.add_message(role: :assistant, content: nil, tool_calls: calls)
    chat.add_message(role: :tool, tool_call_id: "completed", content: "Already done")
    original = chat.messages.dup
    snapshot = Collavre::AiAgent::ApprovalConversation.dump(chat.messages)
    response = RubyLLM::Message.new(role: :assistant, content: "Summary", input_tokens: 10, output_tokens: 2)
    provider = lambda do |**_options, &_block|
      assert_empty chat.tools
      assert_equal %w[completed pending skipped], chat.messages.filter_map(&:tool_call_id)
      assert_equal "Already done", chat.messages.find { |m| m.tool_call_id == "completed" }.content
      %w[pending skipped].each do |id|
        assert_includes chat.messages.find { |m| m.tool_call_id == id }.content, "not executed"
      end
      response
    end
    assert_difference "Collavre::LlmUsage.count", 1 do
      chat.stub(:provider_completion, provider) { assert_equal "Summary", client.ask("Summarize") }
    end
    assert_equal 10, Collavre::LlmUsage.last.input_tokens
    assert_equal original, chat.messages
    assert_equal snapshot, Collavre::AiAgent::ApprovalConversation.dump(chat.messages)
    chat.stub(:provider_completion, ->(**) { raise Faraday::TimeoutError, "timeout" }) do
      assert_nil client.ask("Summarize again")
    end
    assert_equal original, chat.messages
    chat.stub(:provider_completion, ->(**) { raise Collavre::CancelledError, "Stopped" }) do
      assert_raises(Collavre::CancelledError) { client.ask("Summarize again") }
    end
    assert_equal original, chat.messages
  end
end
