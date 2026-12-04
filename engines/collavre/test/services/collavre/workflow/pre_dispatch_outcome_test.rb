# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class PreDispatchOutcomeTest < ActiveSupport::TestCase
      test "an empty outcome allows the turn" do
        outcome = PreDispatchOutcome.allow

        assert_equal "allow", outcome.decision
        assert_equal [ [], [], [] ], [ outcome.reasons, outcome.contexts, outcome.rule_ids ]
        assert_not outcome.block?
        assert_not outcome.ask?
        assert outcome.frozen?
      end

      test "the strictest decision wins and carries its own reasons" do
        outcome = PreDispatchOutcome.from([
          [ 1, HookResult.new(decision: "allow", additional_context: "Be brief", reason: "style") ],
          [ 2, HookResult.new(decision: "ask", reason: "Needs a look") ],
          [ 3, HookResult.new(decision: "ask") ],
          [ 4, HookResult.error("bad template") ],
          [ 5, HookResult.new(decision: "block", reason: "Forbidden") ]
        ])

        assert outcome.block?
        assert_equal [ { rule_id: 5, reason: "Forbidden" } ], outcome.reasons
        assert_equal [ { rule_id: 1, content: "Be brief" } ], outcome.contexts
        assert_equal [ 1, 2, 3, 5 ], outcome.rule_ids
        assert outcome.reasons.frozen?
        assert outcome.reasons.first.frozen?
      end

      test "ask outranks context, and context alone allows the turn" do
        ask = PreDispatchOutcome.from([ [ 1, HookResult.new(decision: "allow", additional_context: "ctx") ],
                                        [ 2, HookResult.new(decision: "ask", reason: "Check") ] ])
        assert ask.ask?
        assert_equal [ { rule_id: 2, reason: "Check" } ], ask.reasons

        context = PreDispatchOutcome.from([ [ 1, HookResult.new(decision: "allow", additional_context: "ctx") ],
                                            [ 2, HookResult.error("broken") ] ])
        assert_equal "allow", context.decision
        assert_equal [ { rule_id: 1, content: "ctx" } ], context.contexts
        assert_equal [ 1 ], context.rule_ids
      end

      test "only errors allow the turn" do
        assert_equal "allow", PreDispatchOutcome.from([ [ 1, HookResult.error("x") ] ]).decision
      end

      test "rejects an unknown decision" do
        assert_raises(ArgumentError) { PreDispatchOutcome.new(decision: "skip") }
      end
    end
  end
end
