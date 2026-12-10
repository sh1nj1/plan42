# frozen_string_literal: true

module Collavre
  module Orchestration
    # What the routing judge answered for one comment and candidate set, or
    # why it could not (error). Plain data so it round-trips through
    # Rails.cache; `fresh` is true only for the call that actually asked the
    # judge, so a cache hit does not log the same decision twice.
    RoutingDecision = Data.define(
      :responder_id, :responder_confidence, :responder_probabilities, :needs_agent_action,
      :required_capability, :required_runtime, :difficulty, :urgency, :latency_ms, :error, :fresh
    ) do
      def self.option_key(agent_id) = "agent_#{agent_id}"

      # @param result [Hash] DecisionQuestions#normalize output
      # @param agent_ids [Array<Integer>] the candidates offered as options
      def self.from_judgment(result, agent_ids:, latency_ms:)
        answers = result.fetch("answers")
        responder = answers.fetch("responder")
        capability = answers.dig("required_capability", "choice")
        runtime = answers.dig("required_runtime", "choice")
        new(
          responder_id: agent_ids.find { |id| option_key(id) == responder["choice"] },
          responder_confidence: responder["confidence"],
          responder_probabilities: responder["probabilities"] || {},
          needs_agent_action: answers.dig("needs_agent_action", "probability"),
          required_capability: capability == RoutingJudge::NONE ? nil : capability,
          required_runtime: runtime == RoutingJudge::NONE ? nil : runtime,
          difficulty: level(answers.dig("difficulty", "score"), RoutingJudge::DIFFICULTY_LEVELS),
          urgency: answers.dig("urgency", "score"),
          latency_ms: latency_ms, error: nil, fresh: true
        )
      end

      def self.failure(error, latency_ms:, fresh: true)
        new(responder_id: nil, responder_confidence: nil, responder_probabilities: {}, needs_agent_action: nil,
            required_capability: nil, required_runtime: nil, difficulty: nil, urgency: nil, latency_ms: latency_ms,
            error: error.to_s.truncate(200), fresh: fresh)
      end

      def self.level(score, levels)
        levels[score.round.clamp(0, levels.size - 1)].to_s if score
      end

      def self.from_cache(attributes)
        new(**attributes.symbolize_keys.merge(fresh: false))
      end

      def failed? = !error.nil?

      # The judge's probability that this agent is the best responder.
      def score_for(agent)
        key = self.class.option_key(agent.id)
        probability = responder_probabilities[key]
        return probability.to_f if probability

        responder_id == agent.id ? responder_confidence.to_f : 0.0
      end

      def to_log
        to_h.except(:fresh, :error, :latency_ms).transform_keys(&:to_s)
      end
    end
  end
end
