# frozen_string_literal: true

module Collavre
  module Orchestration
    # Scores how relevant each candidate agent is to the triggering event, on a
    # 0.0-1.0 scale. The Arbiter's bid strategies use a scorer to pick a
    # responder; thresholds and fallbacks stay in the Arbiter.
    #
    # Subclasses implement #score (one agent at a time). #score_all scores the
    # whole candidate list and defaults to calling #score per agent; a scorer
    # that ranks every candidate at once (e.g. one LLM call) overrides it.
    #
    # Scorers are registered by key, as a class or a class name. A name is
    # resolved on fetch, so registering does not load the scorer (no load-order
    # coupling under eager loading, nothing stale after a code reload):
    #
    #   RelevanceScorer.register(:heuristic, "Collavre::Orchestration::RelevanceScorers::Heuristic")
    #   RelevanceScorer.fetch(:heuristic).new(context, policy_resolver: resolver)
    #   RelevanceScorer.default # => the scorer behind the plain "bid" strategy
    #
    class RelevanceScorer
      DEFAULT_KEY = :heuristic

      @registry = {}

      class << self
        def register(key, klass)
          @registry = @registry.merge(key.to_sym => klass)
        end

        def fetch(key)
          klass = @registry.fetch(key.to_sym) do
            raise KeyError, "Unknown relevance scorer '#{key}' (registered: #{@registry.keys.join(', ')})"
          end
          klass.is_a?(String) ? klass.constantize : klass
        end

        def default
          fetch(DEFAULT_KEY)
        end
      end

      register DEFAULT_KEY, "Collavre::Orchestration::RelevanceScorers::Heuristic"
      # One Jev judge call for every candidate; backs the "jev_bid" strategy.
      register :jev, "Collavre::Orchestration::RelevanceScorers::Jev"

      def initialize(context, policy_resolver: nil)
        @context = context
        @policy_resolver = policy_resolver
      end

      # @param agent [User]
      # @return [Float] relevance in 0.0..1.0
      def score(agent)
        raise NotImplementedError, "#{self.class} must implement #score"
      end

      # @param candidates [Array<User>]
      # @return [Hash{User => Float}] scores in candidate order
      def score_all(candidates)
        candidates.index_with { |agent| score(agent) }
      end

      private

      # Text of the triggering comment/message, or "" when there is none.
      def message_text
        @context.dig("comment", "content") ||
          @context.dig("comment", "body") ||
          @context.dig("message", "content") ||
          ""
      end
    end
  end
end
