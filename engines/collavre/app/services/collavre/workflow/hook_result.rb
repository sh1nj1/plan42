# frozen_string_literal: true

module Collavre
  module Workflow
    # The outcome of one hook run, in the shape Claude Code and Codex hooks
    # use: +decision+ (allow, block, continue, skip, error), a human readable
    # +reason+, optional +additional_context+ for the next prompt, and the
    # handler's +output+ (e.g. a tool result).
    class HookResult < Data.define(:decision, :reason, :additional_context, :output)
      DECISIONS = %w[allow block continue skip error].freeze

      def initialize(decision:, reason: nil, additional_context: nil, output: nil)
        raise ArgumentError, "Unknown hook decision: #{decision.inspect}" unless DECISIONS.include?(decision.to_s)

        super(decision: decision.to_s, reason: reason, additional_context: additional_context, output: output)
      end

      def self.allow(output = nil, reason: nil) = new(decision: "allow", reason: reason, output: output)
      def self.skip(reason) = new(decision: "skip", reason: reason)
      def self.error(reason) = new(decision: "error", reason: reason)

      def to_h
        super.compact.transform_keys(&:to_s)
      end
    end
  end
end
