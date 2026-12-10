# frozen_string_literal: true

require "test_helper"
require "ostruct"

module Collavre
  module Orchestration
    class RoutingJudgeTest < ActiveSupport::TestCase
      SETTINGS = { typesafe_api_key: "ts-key", typesafe_api_base: "https://typesafe.example" }.freeze
      OPTIONS = { "agent_7" => { "id" => 7, "name" => "Writer" } }.freeze

      setup do
        @creative = creatives(:tshirt)
      end

      test "questions offer the candidates plus none, and capabilities only when there are some" do
        judge = RoutingJudge.new

        questions = judge.questions(OPTIONS, [])
        assert_equal %i[needs_agent_action responder difficulty urgency], questions.keys
        assert_equal %w[agent_7 none], questions.dig(:responder, :options).keys
        DecisionQuestions.new(questions)

        with_capability = judge.questions(OPTIONS, %w[creative topic])
        assert_equal %w[creative topic none], with_capability.dig(:required_capability, :options).keys
        DecisionQuestions.new(with_capability)
      end

      test "required_runtime is asked only when a candidate machine reported tools or labels" do
        judge = RoutingJudge.new

        assert_not judge.questions(OPTIONS, %w[creative], []).key?(:required_runtime)

        question = judge.questions(OPTIONS, [], %w[docker ios-build xcode]).fetch(:required_runtime)
        assert_equal :choice, question[:type]
        assert_equal %w[docker ios-build xcode none], question[:options].keys
        assert_match(/hardest to get on another machine/, question[:instructions])
        DecisionQuestions.new(judge.questions(OPTIONS, [], %w[docker ios-build xcode]))
      end

      test "missing Typesafe credentials raise before any client is built" do
        IntegrationSettings::Resolver.stub(:get, nil) do
          AiClient.stub(:new, ->(**) { flunk "no client expected" }) do
            assert_raises(RoutingJudge::MissingCredentialsError) { RoutingJudge.new.judge({}, options: OPTIONS) }
          end
        end
      end

      test "asks Jev once, without retries, within the routing timeout, billed to the system" do
        SystemSetting.create!(key: "jev_routing_timeout_ms", value: "400")
        config = RubyLLM.config.dup
        config.max_retries = 3
        seen = nil
        responder = RubyLLM::Choice.new(choice: "agent_7", probabilities: { "agent_7" => 0.95, "none" => 0.05 }, confidence: 0.95)
        answers = {
          needs_agent_action: RubyLLM::Probability.new(probability: 0.9), responder: responder,
          difficulty: RubyLLM::Score.new(score: 0, levels: [], probabilities: {}, confidence: 0.8),
          urgency: RubyLLM::Score.new(score: 1, levels: [], probabilities: {}, confidence: 0.8)
        }
        context = OpenStruct.new(config: config)
        context.define_singleton_method(:judge) do |input, **options|
          seen = { input: input, options: options, timeout: config.request_timeout, retries: config.max_retries }
          OpenStruct.new(answers: answers, tokens: RubyLLM::Tokens.new(input: 20, output: 2))
        end
        factory = ->(&block) { block.call(config); context }

        result = IntegrationSettings::Resolver.stub(:get, ->(key) { SETTINGS[key] }) do
          RubyLLM.stub(:context, factory) do
            assert_difference -> { LlmUsage.count }, 1 do
              RoutingJudge.new(creative: @creative, topic_id: 42).judge({ "message" => "hi" }, options: OPTIONS)
            end
          end
        end

        assert_equal "agent_7", result.dig("answers", "responder", "choice")
        assert_equal 0.95, result.dig("answers", "responder", "confidence")
        assert_equal({ instructions: RoutingJudge::SYSTEM_PROMPT, input: { "message" => "hi" } }, seen[:input])
        assert_equal "jev-latest", seen.dig(:options, :model)
        assert_equal 0.4, seen[:timeout]
        assert_equal 0, seen[:retries]
        assert_equal "ts-key", config.typesafe_api_key
        assert_equal "https://typesafe.example", config.typesafe_api_base

        usage = LlmUsage.order(:id).last
        assert_nil usage.owner_id
        assert_nil usage.requester_id
        assert_equal "unknown", usage.requester_kind
        assert_equal [], usage.requester_ids
        assert_equal @creative.id, usage.creative_id
        assert_equal 42, usage.topic_id
      end
    end
  end
end
