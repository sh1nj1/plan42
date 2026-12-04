# frozen_string_literal: true

require "test_helper"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Workflow
    class HookAuthorizationTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper

      setup do
        @container = create_rule_container
        @rule = create_workflow_rule(parent: @container, event: "post_response",
          handler: { "type" => "tool", "name" => "pr_monitor", "arguments" => { "topic_id" => 1, "dry" => false } })
        @target = create_workflow_creative(description: "Target")
      end

      test "the digest ignores key order and keeps false values" do
        assert_equal HookAuthorization.digest({ "a" => false, "b" => [ { "y" => 1, "x" => nil } ] }),
                     HookAuthorization.digest({ b: [ { x: nil, y: 1 } ], a: false })
        assert_not_equal HookAuthorization.digest({ "a" => false }), HookAuthorization.digest({ "a" => nil })
      end

      test "the stamped user vouches only for the payload they saved" do
        stamp!(users(:one))
        assert_equal users(:one), authorization.author
        assert authorization.permits?(@target)

        @rule.update!(data: @rule.data.deep_merge("workflow_rule" => { "handler" => { "name" => "other_tool" } }))
        assert_nil authorization.author
        assert_not authorization.permits?(@target)
      end

      test "no stamp, a missing user or no target never permits" do
        assert_nil authorization.author
        assert_nil HookAuthorization.new(nil).author

        stamp!(nil)
        assert_nil authorization.author

        stamp!(users(:one))
        assert_not authorization.permits?(nil)
      end

      test "the author needs admin on the rule and on the target, judged now" do
        outsider = users(:two)
        share = CreativeShare.create!(creative: @container, user: outsider, permission: :admin, shared_by: users(:one))
        stamp!(outsider)
        assert_not authorization.permits?(@target)

        target_share = CreativeShare.create!(creative: @target, user: outsider, permission: :admin, shared_by: users(:one))
        assert authorization.permits?(@target)

        target_share.update!(permission: :write)
        assert_not authorization.permits?(@target)
        share.destroy!
      end

      test "rule settings stamp the saver" do
        payload = @rule.data["workflow_rule"]
        errors = RuleSettings.new(@rule, users(:one)).assign(payload)
        @rule.save!

        assert_empty errors
        assert_equal users(:one), authorization.author
      end

      test "rule settings accept and stamp a pre_dispatch rule" do
        payload = { on: "pre_dispatch", handler: { type: "context", content: "Mind {{ creative.description }}" } }
        errors = RuleSettings.new(@rule, users(:one)).assign(payload)
        @rule.save!

        assert_empty errors
        assert_equal users(:one), authorization.author
        assert HookAuthorization.current?(Rule.from(@rule), @target)
        assert_not HookAuthorization.current?(Rule.from(@rule).with(directive: { "content" => "other" }), @target)
        assert_equal [ Rule.error(:pre_dispatch_handler_mismatch) ],
                     RuleSettings.new(@rule, users(:one)).assign(payload.merge(handler: { type: "tool", name: "pr_monitor" }))
      end

      test "a metadata edit cannot set or drop the stamp" do
        assert_includes Creative.reserved_metadata_keys, HookAuthorization::KEY
      end

      private

      def authorization = HookAuthorization.new(@rule.reload)

      def stamp!(user)
        @rule.update!(data: HookAuthorization.stamp(@rule.data, user))
      end
    end
  end
end
