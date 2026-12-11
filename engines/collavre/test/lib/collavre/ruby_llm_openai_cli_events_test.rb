# frozen_string_literal: true

require "test_helper"
require "ostruct"

module Collavre
  # Guards the initializer patch that keeps cli-openai-proxy's x_cli_events,
  # which RubyLLM's OpenAI provider would otherwise drop.
  class RubyLlmOpenaiCliEventsTest < ActiveSupport::TestCase
    EVENT = { "id" => "t1", "phase" => "result", "name" => "Bash", "output" => "a.txt", "ok" => true }.freeze

    def provider
      RubyLLM::Protocols::ChatCompletions.allocate
    end

    test "build_chunk keeps streamed x_cli_events next to reasoning_content" do
      chunk = provider.send(:build_chunk, "choices" => [
        { "delta" => { "reasoning_content" => "Bash(ls)", "x_cli_events" => [ EVENT, "junk" ] } }
      ])

      assert_equal [ EVENT ], chunk.cli_events
      assert_equal "Bash(ls)", chunk.thinking.text
    end

    test "build_chunk leaves cli_events empty for ordinary and malformed chunks" do
      assert_equal [], provider.send(:build_chunk, "choices" => [ { "delta" => { "content" => "hi" } } ]).cli_events
      assert_equal [], provider.send(:build_chunk, "usage" => { "prompt_tokens" => 1 }).cli_events
      assert_equal [], provider.send(:build_chunk, "choices" => [ { "delta" => { "x_cli_events" => EVENT } } ]).cli_events
    end

    test "parse_completion_body keeps x_cli_events of a non-streaming message" do
      body = { "choices" => [ { "message" => { "role" => "assistant", "content" => "done", "x_cli_events" => [ EVENT ] } } ] }
      message = provider.send(:parse_completion_body, body, raw: nil)

      assert_equal "done", message.content
      assert_equal [ EVENT ], message.cli_events

      plain = { "choices" => [ { "message" => { "role" => "assistant", "content" => "done" } } ] }
      assert_equal [], provider.send(:parse_completion_body, plain, raw: nil).cli_events
      assert_raises(RubyLLM::Error) { provider.send(:parse_completion_body, {}, raw: nil) }
    end

    test "build_chunk keeps the proxy's last-call usage from the usage chunk" do
      context = { "input_tokens" => 35_023, "output_tokens" => 125, "context_window" => 475_000 }
      chunk = provider.send(:build_chunk, "choices" => [], "usage" => { "prompt_tokens" => 9, "x_context" => context })

      assert_equal context, chunk.context_usage
      assert_equal 9, chunk.tokens.input
      assert_nil provider.send(:build_chunk, "usage" => { "prompt_tokens" => 1 }).context_usage
      assert_nil provider.send(:build_chunk, "choices" => [ { "delta" => { "content" => "hi" } } ], "usage" => nil).context_usage
    end

    test "parse_completion_body keeps the last-call usage of a non-streaming message" do
      context = { "input_tokens" => 10, "output_tokens" => 2 }
      body = { "choices" => [ { "message" => { "role" => "assistant", "content" => "done" } } ],
               "usage" => { "prompt_tokens" => 30, "x_context" => context } }

      assert_equal context, provider.send(:parse_completion_body, body, raw: nil).context_usage
      assert_nil provider.send(:parse_completion_body, body.except("usage"), raw: nil).context_usage
      assert_nil RubyLLM::Message.new(role: :assistant, content: "hi").context_usage
    end

    test "messages from other providers report no cli_events" do
      assert_equal [], RubyLLM::Message.new(role: :assistant, content: "hi").cli_events
    end
  end
end
