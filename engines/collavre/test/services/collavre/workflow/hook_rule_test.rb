# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class HookRuleTest < ActiveSupport::TestCase
      PR_PATTERN = 'https://github\.com/[\w.-]+/[\w.-]+/pull/\d+'
      JUDGE = {
        "questions" => { "has_pr" => { "type" => "choice", "instructions" => "Does it share a PR?",
                                        "options" => { "YES" => "yes", "NO" => "no" } },
                         "risk" => { "type" => "probability" } },
        "pass_if" => { "has_pr" => "YES", "risk" => { "lte" => 0.5 } }
      }.freeze

      test "parses a post_response tool rule into an immutable hook rule" do
        rule, errors = Rule.parse(creative_with(tool_payload("when" => { "body_pattern" => PR_PATTERN, "judge" => JUDGE })))

        assert_empty errors
        assert rule.hook?
        refute rule.responder?
        assert_equal "tool", rule.handler_type
        assert_equal({ "name" => "pr_monitor", "arguments" => { "topic_id" => "{{ topic.id }}", "pr_url" => "{{ match }}" } }, rule.tool)
        assert rule.tool.frozen?
        assert rule.tool["arguments"].frozen?
        assert rule.conditions["judge"]["pass_if"].frozen?
      end

      test "routed rules carry no tool" do
        rule, = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "human" }))

        assert_nil rule.tool
        refute rule.hook?
      end

      test "a hook event takes only a tool handler, and a tool handler only a hook event" do
        [
          { "on" => "post_response", "handler" => { "type" => "agent" } },
          { "on" => "comment_created", "handler" => { "type" => "tool", "name" => "pr_monitor" } }
        ].each do |payload|
          rule, errors = Rule.parse(creative_with(payload))

          assert_nil rule
          assert_equal [ Rule.error(:hook_handler_mismatch) ], errors
        end
      end

      test "a hook rule cannot set routing options" do
        { "emits" => "comment_created", "topic_name" => "Main", "topic_seed" => "branch_main",
          "run" => { "mode" => "once" } }.each do |key, value|
          rule, errors = Rule.parse(creative_with(tool_payload(key => value)))

          assert_nil rule, key
          assert_includes errors, Rule.error(:hook_routing_options)
        end
      end

      test "a routed rule cannot emit a hook event" do
        rule, errors = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "human" },
          "emits" => "post_response"))

        assert_nil rule
        assert_equal [ Rule.error(:hook_emit, event: "post_response") ], errors
      end

      test "a judge condition needs a hook event" do
        rule, errors = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "human" },
          "when" => { "judge" => JUDGE }))

        assert_nil rule
        assert_equal [ Rule.error(:judge_requires_hook) ], errors
      end

      test "the tool name is required and must look like a tool name" do
        [ nil, "", "Bad Name", 42, "x" * 65 ].each do |name|
          rule, errors = Rule.parse(creative_with(tool_payload("handler" => { "type" => "tool", "name" => name })))

          assert_nil rule
          assert_equal [ Rule.error(:missing_tool) ], errors, name.inspect
        end
      end

      test "tool arguments must be a small map of literals and valid Liquid templates" do
        [
          [],
          { "Bad Key" => "x" },
          { "pr_url" => "{{ match" },
          { "nested" => { "a" => 1 } },
          (1..21).to_h { |index| [ "arg#{index}", index ] }
        ].each do |arguments|
          rule, errors = Rule.parse(creative_with(tool_payload("handler" => { "type" => "tool", "name" => "pr_monitor", "arguments" => arguments })))

          assert_nil rule
          assert_equal [ Rule.error(:invalid_structure) ], errors, arguments.inspect
        end

        rule, errors = Rule.parse(creative_with(tool_payload("handler" => {
          "type" => "tool", "name" => "pr_monitor", "arguments" => { "count" => 3, "dry_run" => false, "pr_url" => "{{ match }}" }
        })))
        assert_empty errors
        assert_equal 3, rule.tool["arguments"]["count"]

        rule, = Rule.parse(creative_with(tool_payload("handler" => { "type" => "tool", "name" => "pr_monitor" })))
        assert_equal({}, rule.tool["arguments"])
      end

      test "body_pattern must be a compilable, bounded regular expression" do
        [ "", "(", 42, "a" * 501 ].each do |pattern|
          rule, errors = Rule.parse(creative_with(tool_payload("when" => { "body_pattern" => pattern })))

          assert_nil rule, pattern.inspect
          assert_equal [ Rule.error(:invalid_structure) ], errors
        end
      end

      test "a malformed judge is invalid" do
        [
          "judge",
          JUDGE.merge("extra" => 1),
          JUDGE.merge("questions" => {}),
          JUDGE.merge("pass_if" => {}),
          JUDGE.merge("pass_if" => { "unknown" => "YES" }),
          JUDGE.merge("pass_if" => { "has_pr" => "MAYBE" }),
          JUDGE.merge("pass_if" => { "has_pr" => [] }),
          JUDGE.merge("pass_if" => { "risk" => 0.5 }),
          JUDGE.merge("pass_if" => { "risk" => { "between" => 0.5 } }),
          JUDGE.merge("pass_if" => { "risk" => { "gte" => "high" } }),
          JUDGE.merge("questions" => { "has_pr" => { "type" => "choice", "options" => { "YES" => "only one" } } })
        ].each do |judge|
          rule, errors = Rule.parse(creative_with(tool_payload("when" => { "judge" => judge })))

          assert_nil rule, judge.inspect
          assert_equal [ Rule.error(:invalid_structure) ], errors
        end
      end

      test "choice expectations may list several options" do
        judge = JUDGE.merge("pass_if" => { "has_pr" => %w[YES NO] })
        rule, errors = Rule.parse(creative_with(tool_payload("when" => { "judge" => judge })))

        assert_empty errors
        assert rule
      end

      private

      def tool_payload(overrides = {})
        {
          "on" => "post_response",
          "handler" => { "type" => "tool", "name" => "pr_monitor",
                         "arguments" => { "topic_id" => "{{ topic.id }}", "pr_url" => "{{ match }}" } }
        }.merge(overrides)
      end

      def creative_with(payload)
        OpenStruct.new(id: 42, data: { "kind" => "workflow_rule", "workflow_rule" => payload })
      end
    end
  end
end
