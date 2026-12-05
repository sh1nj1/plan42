# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class PreDispatchRuleTest < ActiveSupport::TestCase
      test "parses block, ask and context directives into immutable hook rules" do
        rule, errors = Rule.parse(creative_with(payload("block", "reason" => "No secrets: {{ comment.content }}")))

        assert_empty errors
        assert rule.hook?
        assert_equal "block", rule.handler_type
        assert_equal({ "reason" => "No secrets: {{ comment.content }}" }, rule.directive)
        assert rule.directive.frozen?

        rule, errors = Rule.parse(creative_with(payload("ask")))
        assert_empty errors
        assert_nil rule.directive

        rule, errors = Rule.parse(creative_with(payload("context", "content" => "Follow {{ creative.description }}",
                                                         "reason" => "house style")))
        assert_empty errors
        assert_equal({ "content" => "Follow {{ creative.description }}", "reason" => "house style" }, rule.directive)
      end

      test "a re-parsed rule equals the rule it was parsed from" do
        creative = creative_with(payload("context", "content" => "Be brief"))

        assert_equal Rule.from(creative), Rule.from(creative)
        assert_not_equal Rule.from(creative), Rule.from(creative_with(payload("context", "content" => "Be long")))
      end

      test "pre_dispatch takes only directives and directives only pre_dispatch" do
        [
          { "on" => "pre_dispatch", "handler" => { "type" => "agent" } },
          { "on" => "pre_dispatch", "handler" => { "type" => "tool", "name" => "pr_monitor" } },
          { "on" => "post_response", "handler" => { "type" => "block" } },
          { "on" => "comment_created", "handler" => { "type" => "ask" } },
          { "on" => "child_added", "handler" => { "type" => "context", "content" => "x" } }
        ].each do |source|
          rule, errors = Rule.parse(creative_with(source))

          assert_nil rule, source.inspect
          assert_equal [ Rule.error(:pre_dispatch_handler_mismatch) ], errors, source.inspect
        end
      end

      test "a pre_dispatch rule cannot set routing options but may use a judge" do
        rule, errors = Rule.parse(creative_with(payload("block").merge("topic_name" => "Main")))
        assert_nil rule
        assert_equal [ Rule.error(:hook_routing_options) ], errors

        judge = { "questions" => { "risky" => { "type" => "choice", "instructions" => "Risky?",
                                                 "options" => { "YES" => "yes", "NO" => "no" } } },
                  "pass_if" => { "risky" => "YES" } }
        rule, errors = Rule.parse(creative_with(payload("block").merge("when" => { "judge" => judge })))
        assert_empty errors
        assert rule.conditions.key?("judge")
      end

      test "a rule cannot emit pre_dispatch" do
        rule, errors = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "human" },
                                                "emits" => "pre_dispatch"))

        assert_nil rule
        assert_equal [ Rule.error(:hook_emit, event: "pre_dispatch") ], errors
      end

      test "the reason must be a bounded Liquid template" do
        [ 42, "x" * 501, "{{ comment.content" ].each do |reason|
          rule, errors = Rule.parse(creative_with(payload("ask", "reason" => reason)))

          assert_nil rule, reason.inspect
          assert_equal [ Rule.error(:directive_reason_invalid, count: 500) ], errors
        end
      end

      test "context needs bounded Liquid content and other directives take none" do
        [ nil, "", "  " ].each do |content|
          rule, errors = Rule.parse(creative_with(payload("context", "content" => content)))

          assert_nil rule
          assert_equal [ Rule.error(:context_content_missing) ], errors
        end
        rule, errors = Rule.parse(creative_with(payload("context")))
        assert_nil rule
        assert_equal [ Rule.error(:context_content_missing) ], errors

        [ "x" * 4001, "{% if %}", [ "list" ] ].each do |content|
          rule, errors = Rule.parse(creative_with(payload("context", "content" => content)))

          assert_nil rule
          assert_equal [ Rule.error(:context_content_invalid, count: 4000) ], errors
        end

        rule, errors = Rule.parse(creative_with(payload("block", "content" => "smuggled")))
        assert_nil rule
        assert_equal [ Rule.error(:directive_content_forbidden) ], errors
      end

      test "every new parser error has an English and a Korean message" do
        %i[pre_dispatch_handler_mismatch directive_reason_invalid directive_content_forbidden
           context_content_missing context_content_invalid].each do |key|
          %i[en ko].each do |locale|
            assert I18n.exists?("collavre.workflow.rule.errors.#{key}", locale), "#{locale}.#{key}"
          end
        end
      end

      private

      def payload(type, handler = {})
        { "on" => "pre_dispatch", "handler" => { "type" => type }.merge(handler) }
      end

      def creative_with(payload)
        OpenStruct.new(id: 42, data: { "kind" => "workflow_rule", "workflow_rule" => payload })
      end
    end
  end
end
