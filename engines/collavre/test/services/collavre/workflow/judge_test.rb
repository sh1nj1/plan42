# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class JudgeTest < ActiveSupport::TestCase
      CONFIG = {
        "questions" => {
          "has_pr" => { "type" => "choice", "options" => { "YES" => "yes", "NO" => "no" } },
          "risk" => { "type" => "probability" }
        },
        "pass_if" => { "has_pr" => "YES", "risk" => { "gte" => 0.2, "lte" => 0.8 } }
      }.freeze

      FakeClient = Struct.new(:answers, :error, :inputs) do
        def judge(input, questions:)
          inputs << [ input, questions ]
          raise error if error

          { "answers" => answers, "reason" => "", "source" => "judge" }
        end
      end

      setup do
        @creative = Creative.create!(user: users(:one), description: "Judge target")
      end

      test "passes when every answer meets pass_if" do
        client = fake_client("YES", 0.5)

        assert judge_with(client).pass?
        assert_equal "Here is https://github.com/o/r/pull/1", client.inputs.first.first
      end

      test "fails when a choice or a bound is not met" do
        refute judge_with(fake_client("NO", 0.5)).pass?
        refute judge_with(fake_client("YES", 0.1)).pass?
        refute judge_with(fake_client("YES", 0.9)).pass?
      end

      test "a choice may accept several options" do
        config = CONFIG.merge("pass_if" => { "has_pr" => %w[YES NO] })

        assert judge_with(fake_client("NO", 0.0), config: config).pass?
      end

      test "fails without asking when the comment is blank" do
        client = fake_client("YES", 0.5)

        refute judge_with(client, content: " ").pass?
        assert_empty client.inputs
      end

      test "a judge error fails the condition" do
        client = FakeClient.new({}, RuntimeError.new("boom"), [])

        refute judge_with(client).pass?
      end

      test "uses a judge agent shared on the creative, billed to the agent" do
        agent = users(:ai_bot)
        agent.update!(llm_api_key: "agent-key")
        built = nil
        client = fake_client("YES", 0.5)
        builder = ->(**options) { built = options; client }

        @creative.define_singleton_method(:find_ai_agent) { |*, **| agent }
        Creative.stub(:find_by, @creative) do
          AiClient.stub(:new, builder) { assert judge_for(@creative).pass? }
        end

        assert_equal agent.llm_vendor, built[:vendor]
        assert_equal "agent-key", built[:llm_api_key]
        assert_equal agent, built.dig(:context, :user)
        assert_equal 30, built[:request_timeout_seconds].call
      end

      test "falls back to the deployment Typesafe judge, billed to the comment author" do
        built = nil
        builder = ->(**options) { built = options; fake_client("YES", 0.5) }
        settings = { typesafe_api_key: "ts-key", typesafe_api_base: "https://typesafe.example" }

        IntegrationSettings::Resolver.stub(:get, ->(key) { settings[key] }) do
          AiClient.stub(:new, builder) { assert judge_for(@creative, user_id: users(:two).id, task_id: task.id).pass? }
        end

        assert_equal "typesafe", built[:vendor]
        assert_equal "ts-key", built[:llm_api_key]
        assert_equal users(:two), built.dig(:context, :user)
        assert_equal task, built.dig(:context, :usage_source_task)
      end

      test "fails when no judge is available" do
        IntegrationSettings::Resolver.stub(:get, nil) do
          AiClient.stub(:new, ->(**) { flunk "no client expected" }) { refute judge_for(@creative).pass? }
        end
      end

      private

      def task
        @task ||= Task.create!(name: "Reply", status: "done", agent: users(:ai_bot))
      end

      def fake_client(choice, probability)
        FakeClient.new({ "has_pr" => { "choice" => choice }, "risk" => { "probability" => probability } }, nil, [])
      end

      def judge_with(client, config: CONFIG, content: "Here is https://github.com/o/r/pull/1")
        judge = Judge.new(config, { "comment" => { "content" => content }, "creative" => { "id" => @creative.id } })
        judge.define_singleton_method(:client) { client }
        judge
      end

      def judge_for(creative, user_id: nil, task_id: nil)
        context = { "comment" => { "content" => "PR https://github.com/o/r/pull/1", "user_id" => user_id },
                    "creative" => { "id" => creative.id } }
        context["task"] = { "id" => task_id } if task_id
        Judge.new(CONFIG, context, rule_id: 7)
      end
    end
  end
end
