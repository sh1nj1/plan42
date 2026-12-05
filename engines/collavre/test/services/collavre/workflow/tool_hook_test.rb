# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class ToolHookTest < ActiveSupport::TestCase
      test "casts rendered arguments to the tool's declared parameter types" do
        hook = hook_for({ "count" => "{{ comment.id }}", "ratio" => "0.5", "dry_run" => "false", "label" => "{{ agent.name }}", "flag" => true })
        types = { "count" => :integer, "ratio" => :number, "dry_run" => :boolean, "label" => :string }

        arguments = hook.stub(:parameter_types, types) { hook.send(:render_arguments, "custom_tool", nil) }

        assert_equal({ "count" => 7, "ratio" => 0.5, "dry_run" => false, "label" => "Bot", "flag" => true }, arguments)
      end

      test "an unknown tool has no declared types, so arguments stay as rendered" do
        assert_equal({}, hook_for({}).send(:parameter_types, "no_such_tool"))
      end

      test "reads parameter types from the registered tool" do
        RailsMcpEngine::Engine.build_tools!

        assert_equal({ "topic_id" => :integer, "pr_url" => :string }, hook_for({}).send(:parameter_types, "pr_monitor"))
      end

      test "runs the tool for the task's workspace user" do
        task = Task.create!(name: "Reply", status: "done", agent: users(:ai_bot),
          trigger_event_payload: { "workspace_user_id" => users(:one).id })

        assert_equal users(:one), hook_for({}, task: task).send(:workspace_user)
        assert_nil hook_for({}).send(:workspace_user)
      end

      private

      def hook_for(arguments, task: nil)
        rule = Rule.new(creative_id: 1, event_name: "post_response", conditions: {}, handler_type: "tool",
          agent_ids: [], emits: nil, tool: { "name" => "custom_tool", "arguments" => arguments })
        ToolHook.new(rule, { "comment" => { "id" => 7 }, "agent" => { "name" => "Bot" } }, agent: users(:ai_bot), task: task)
      end
    end
  end
end
