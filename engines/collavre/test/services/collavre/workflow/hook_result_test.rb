# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class HookResultTest < ActiveSupport::TestCase
      test "builds the shared hook outcomes" do
        assert_equal({ "decision" => "allow", "output" => { "ok" => true } }, HookResult.allow({ "ok" => true }).to_h)
        assert_equal({ "decision" => "allow", "reason" => "fine" }, HookResult.allow(reason: "fine").to_h)
        assert_equal({ "decision" => "skip", "reason" => "why" }, HookResult.skip("why").to_h)
        assert_equal({ "decision" => "error", "reason" => "boom" }, HookResult.error("boom").to_h)
        assert_equal "block", HookResult.new(decision: :block, additional_context: "ctx").decision
      end

      test "ranks results by how strongly they hold a turn back" do
        ranks = [
          HookResult.new(decision: "block"), HookResult.new(decision: "ask"),
          HookResult.new(decision: "allow", additional_context: "ctx"), HookResult.allow,
          HookResult.skip("no"), HookResult.error("boom")
        ].map(&:strictness)

        assert_equal [ 3, 2, 1, 0, -1, -1 ], ranks
      end

      test "rejects an unknown decision" do
        assert_raises(ArgumentError) { HookResult.new(decision: "maybe") }
      end
    end
  end
end
