# frozen_string_literal: true

module Collavre
  module Workflow
    # What the pre_dispatch rules decided for one agent turn
    # (Workflow::PreDispatchHooks):
    #
    #   decision  "allow", "ask" or "block": the strictest rule wins
    #             (block > ask > allow with context > allow)
    #   reasons   [{ rule_id:, reason: }] from the rules that set the decision
    #   contexts  [{ rule_id:, content: }] from context rules, in priority order
    #   rule_ids  every rule that matched and decided, in priority order
    #
    # Rules that failed (HookResult error) are left out: a broken rule never
    # holds a turn back.
    class PreDispatchOutcome < Data.define(:decision, :reasons, :contexts, :rule_ids)
      DECISIONS = %w[allow ask block].freeze

      def self.allow = new(decision: "allow")

      # +evaluated+ is [[rule_id, HookResult]] in priority order.
      def self.from(evaluated)
        decided = evaluated.reject { |_, result| result.strictness.negative? }
        decision = decided.map(&:last).max_by(&:strictness)&.decision
        decision = "allow" unless DECISIONS.include?(decision)
        new(
          decision: decision,
          reasons: decided.filter_map { |id, result| { rule_id: id, reason: result.reason } if result.decision == decision && result.reason.present? },
          contexts: decided.filter_map { |id, result| { rule_id: id, content: result.additional_context } if result.additional_context.present? },
          rule_ids: decided.map(&:first)
        )
      end

      def initialize(decision:, reasons: [], contexts: [], rule_ids: [])
        raise ArgumentError, "Unknown pre_dispatch decision: #{decision.inspect}" unless DECISIONS.include?(decision)

        super(decision: decision.freeze, reasons: reasons.map(&:freeze).freeze,
              contexts: contexts.map(&:freeze).freeze, rule_ids: rule_ids.dup.freeze)
      end

      def block? = decision == "block"
      def ask? = decision == "ask"
    end
  end
end
