# frozen_string_literal: true

require "test_helper"

module Collavre
  module Creatives
    class LoopRunsControllerTest < ActionDispatch::IntegrationTest
      setup do
        @owner = users(:one)
        @reader = users(:two)
        @creative = Creative.create!(user: @owner, description: "Login redirect bug")
        @topic = @creative.main_topic
        CreativeShare.create!(creative: @creative, user: @reader, shared_by: @owner, permission: :read)
      end

      test "returns the topic's live loop with the controls its state allows" do
        rule = Creative.create!(user: @owner, description: "New task automation", data: { "kind" => "workflow_rule" })
        seed_loop!(@creative, TriggerLoopConfig.build(@topic.id, source: "rule", state: "running", current_iteration: 3,
                                                                 agent_id: users(:ai_bot).id, rule_id: rule.id))
        sign_in_as(@owner, password: "password")

        get collavre.creative_loop_run_path(@creative, topic_id: @topic.id), as: :json

        assert_response :success
        body = response.parsed_body
        assert_equal({ "state" => "running", "iteration" => 3, "max" => 10, "source" => "rule", "agent_name" => "AI Bot",
                       "creative_id" => @creative.id, "topic_id" => @topic.id, "creative_title" => "Login redirect bug",
                       "rule_title" => "New task automation", "actions" => %w[pause stop] }, body["loop"])
        assert_equal "running", body.dig("automation", "loop", "state")
      end

      test "offers resume for a paused loop and restart for a finished one" do
        sign_in_as(@owner, password: "password")
        { "paused" => %w[resume stop], "stuck" => %w[resume restart stop], "completed" => %w[restart stop] }.each do |state, actions|
          seed_loop!(@creative, TriggerLoopConfig.build(@topic.id, state: state))

          get collavre.creative_loop_run_path(@creative, topic_id: @topic.id), as: :json

          assert_equal actions, response.parsed_body.dig("loop", "actions"), state
        end
      end

      test "readers see the loop without controls or unreadable rule titles" do
        rule = Creative.create!(user: @owner, description: "Private rule", data: { "kind" => "workflow_rule" })
        seed_loop!(@creative, TriggerLoopConfig.build(@topic.id, source: "rule", rule_id: rule.id))
        sign_in_as(@reader, password: "password")

        get collavre.creative_loop_run_path(@creative, topic_id: @topic.id), as: :json

        assert_response :success
        assert_equal [], response.parsed_body.dig("loop", "actions")
        assert_nil response.parsed_body.dig("loop", "rule_title")
      end

      test "a topic without a live loop, or of another creative, has none" do
        other = Creative.create!(user: @owner, description: "Other")
        seed_loop!(other, TriggerLoopConfig.build(other.main_topic.id))
        sign_in_as(@owner, password: "password")

        get collavre.creative_loop_run_path(@creative, topic_id: @topic.id), as: :json
        assert_equal({ "loop" => nil, "automation" => nil }, response.parsed_body)

        get collavre.creative_loop_run_path(@creative, topic_id: other.main_topic.id), as: :json
        assert_nil response.parsed_body["loop"]
      end

      test "linked rows read the origin's topics" do
        seed_loop!(@creative, TriggerLoopConfig.build(@topic.id, state: "paused"))
        shell = Creative.create!(user: @owner, description: "Shell", origin: @creative)
        sign_in_as(@owner, password: "password")

        get collavre.creative_loop_run_path(shell, topic_id: @topic.id), as: :json

        assert_equal "paused", response.parsed_body.dig("loop", "state")
        assert_equal @creative.id, response.parsed_body.dig("loop", "creative_id")
      end

      test "rejects missing creatives and users without read access" do
        sign_in_as(users(:three), password: "password")

        get collavre.creative_loop_run_path(@creative, topic_id: @topic.id), as: :json
        assert_response :forbidden

        get collavre.creative_loop_run_path(creative_id: 0, topic_id: @topic.id), as: :json
        assert_response :not_found
      end
    end
  end
end
