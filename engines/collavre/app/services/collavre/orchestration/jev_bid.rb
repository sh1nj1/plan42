# frozen_string_literal: true

module Collavre
  module Orchestration
    # The "jev_bid" arbitration strategy: the Jev routing judge decides who
    # answers an ambient comment, or that nobody should. Forced routing (review
    # author, @mention, a topic's pinned primary agent) never reaches here.
    #
    #   1. CandidateFilter drops agents that cannot run now; none left => [].
    #   2. One judge call (RelevanceScorers::Jev) over the kept candidates.
    #   3. Gate on the responder answer's confidence:
    #      - above SystemSetting.jev_routing_high_confidence: the judge's pick,
    #        or nobody when it picked "none";
    #      - from jev_routing_low_confidence up to the high threshold: the
    #        heuristic bid strategy decides;
    #      - below the low threshold: nobody.
    #      A required tool category, and a tool or label the agent's machine
    #      must have, narrow the field first: a pick lacking either falls back
    #      to the heuristic bid among the agents that have both, or among
    #      everyone when nobody does. Routing never blocks the work.
    #   4. The judge failing (timeout, error, no credentials) fails open to the
    #      heuristic bid.
    #
    # The judged difficulty only orders the heuristic fallback: agents whose
    # model tier covers it come first, lowest such tier first, so ties and the
    # bid fallback go to the cheapest capable agent.
    #
    # Each decision the judge actually made is written to ActivityLog as
    # "routing_decision"; a cached decision is not logged again.
    class JevBid
      ACTIVITY = "routing_decision"

      Outcome = Data.define(:agents, :name, :reason)

      # fallback: the heuristic bid strategy, called with the candidates to rank.
      def initialize(context, policy_resolver:, fallback:)
        @context = context
        @policy_resolver = policy_resolver
        @fallback = fallback
      end

      def call(candidates)
        filtered = CandidateFilter.new.call(candidates)
        return [] if filtered.kept.empty?

        scorer = RelevanceScorer.fetch(:jev).new(@context, policy_resolver: @policy_resolver)
        scorer.score_all(filtered.kept)
        decision = scorer.decision
        outcome = gate(decision, filtered.kept)
        log(filtered, decision, outcome) if decision.fresh
        outcome.agents
      end

      private

      def gate(decision, kept)
        return heuristic(kept, decision, "fail_open", decision.error) if decision.failed?

        confidence = decision.responder_confidence
        return heuristic(kept, decision, "fallback_heuristic", "no_confidence") if confidence.nil?
        return silent("low_confidence") if confidence < SystemSetting.jev_routing_low_confidence
        return heuristic(kept, decision, "fallback_heuristic", "medium_confidence") if confidence <= SystemSetting.jev_routing_high_confidence

        confident_pick(decision, kept)
      end

      def confident_pick(decision, kept)
        pick = kept.find { |agent| agent.id == decision.responder_id }
        return silent("jev_none") unless pick
        return heuristic(kept, decision, "fallback_heuristic", "pick_lacks_capability") unless capable?(pick, decision)
        return heuristic(kept, decision, "fallback_heuristic", "pick_lacks_runtime") unless equipped?(pick, decision)

        Outcome.new([ pick ], "assigned", "jev_pick")
      end

      def silent(reason)
        Outcome.new([], "silent", reason)
      end

      def heuristic(kept, decision, name, reason)
        pool = kept.select { |agent| capable?(agent, decision) && equipped?(agent, decision) }.presence || kept
        Outcome.new(@fallback.call(by_difficulty(pool, decision.difficulty)), name, reason)
      end

      def capable?(agent, decision)
        decision.required_capability.nil? ||
          RelevanceScorers::Jev.categories_for(agent).include?(decision.required_capability)
      end

      # An agent whose gateway reported nothing counts as lacking the condition.
      def equipped?(agent, decision)
        decision.required_runtime.nil? ||
          RelevanceScorers::Jev.runtime_features_for(agent).include?(decision.required_runtime)
      end

      # Agents whose tier covers the difficulty first, lowest tier first; then
      # the rest, strongest first. Stable within a tier.
      def by_difficulty(agents, difficulty)
        levels = RoutingJudge::DIFFICULTY_LEVELS.map(&:to_s)
        target = levels.index(difficulty)
        return agents unless target

        agents.each_with_index.sort_by do |agent, index|
          rank = levels.index(LlmTier.for(agent.llm_model).to_s)
          rank >= target ? [ 0, rank, index ] : [ 1, -rank, index ]
        end.map(&:first)
      end

      def log(filtered, decision, outcome)
        ActivityLog.create!(
          activity: ACTIVITY, comment_id: @context.dig("comment", "id"), creative_id: @context.dig("creative", "id"),
          log: {
            "strategy" => "jev_bid",
            "candidates" => filtered.kept.map(&:id),
            "rejections" => filtered.rejections.to_h { |id, reason| [ id.to_s, reason.to_s ] },
            "jev" => decision.to_log.merge("choice" => choice(decision)),
            "latency_ms" => decision.latency_ms,
            "outcome" => outcome.name, "reason" => outcome.reason,
            "selected" => outcome.agents.map(&:id)
          }
        )
      rescue StandardError => e
        Rails.logger.error("[JevBid] failed to log routing decision: #{e.class}: #{e.message}")
      end

      def choice(decision)
        return if decision.failed?

        decision.responder_id ? RoutingDecision.option_key(decision.responder_id) : RoutingJudge::NONE
      end
    end
  end
end
