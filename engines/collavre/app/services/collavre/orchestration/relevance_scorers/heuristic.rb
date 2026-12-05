# frozen_string_literal: true

module Collavre
  module Orchestration
    module RelevanceScorers
      # Default bid scorer: keyword overlap between the message and the agent's
      # expertise (50%) plus the agent's recent participation in the topic (30%).
      class Heuristic < RelevanceScorer
        KEYWORD_WEIGHT = 0.5
        PARTICIPATION_WEIGHT = 0.3

        def score(agent)
          text = message_text
          return 0.0 if text.blank?

          (keyword_score(agent, text) * KEYWORD_WEIGHT) +
            (participation_score(agent) * PARTICIPATION_WEIGHT)
        end

        private

        # Score based on keyword overlap between message and agent's expertise
        def keyword_score(agent, text)
          expertise_text = expertise_text(agent)
          return 0.0 if expertise_text.blank?

          message_words = tokenize(text.downcase)
          expertise_words = tokenize(expertise_text.downcase)
          return 0.0 if message_words.empty? || expertise_words.empty?

          common_words = message_words & expertise_words

          # Weighted by how many message words appear in expertise
          # (more relevant if agent knows about what user is asking)
          message_coverage = common_words.size.to_f / message_words.size
          expertise_density = common_words.size.to_f / [ expertise_words.size, 50 ].min

          (message_coverage * 0.7 + expertise_density * 0.3).clamp(0.0, 1.0)
        end

        def expertise_text(agent)
          texts = []

          # From agent's system_prompt (primary source for AI agents)
          texts << agent.system_prompt if agent.respond_to?(:system_prompt) && agent.system_prompt.present?

          # From AI agent profile (for nested ai_agent association)
          if agent.respond_to?(:ai_agent) && agent.ai_agent.present?
            texts << agent.ai_agent.system_prompt if agent.ai_agent.respond_to?(:system_prompt)
            texts << agent.ai_agent.description if agent.ai_agent.respond_to?(:description)
          end

          # From name (can indicate specialty)
          texts << agent.name if agent.respond_to?(:name)

          texts.compact.join(" ")
        end

        # Score based on recent participation in this topic
        def participation_score(agent)
          topic_id = @context.dig("topic", "id")
          return 0.0 if topic_id.blank?

          cache_key = "orchestrator:participation:topic:#{topic_id}:agent:#{agent.id}"
          cached = Rails.cache.read(cache_key)
          return cached if cached.present?

          recent_count = Comment
            .where(topic_id: topic_id, user_id: agent.id)
            .where("created_at > ?", 24.hours.ago)
            .count

          # Normalize: 0 comments = 0, 5+ comments = 1.0
          score = [ recent_count / 5.0, 1.0 ].min

          Rails.cache.write(cache_key, score, expires_in: 5.minutes)
          score
        end

        # Simple tokenization: drop punctuation, split on whitespace, skip short words
        def tokenize(text)
          text
            .gsub(/[^\p{L}\p{N}\s]/, " ")
            .split(/\s+/)
            .reject { |w| w.length < 3 }
            .uniq
        end
      end
    end
  end
end
