# frozen_string_literal: true

module Collavre
  module Orchestration
    module RelevanceScorers
      # Scores every candidate with one call to the Jev routing judge
      # (RoutingJudge). A candidate's score is the judge's probability that it
      # is the best responder; #decision keeps the whole answer (the "none"
      # option, needs_agent_action, required capability, required machine
      # tool or label, difficulty, urgency)
      # for the jev_bid strategy to gate on.
      #
      # Selection can run more than once for the same comment, so the decision
      # is cached per comment and candidate set and the judge is asked once.
      # A judge that fails (timeout, error, no credentials) yields a failed
      # decision instead of raising: routing must fail open.
      class Jev < RelevanceScorer
        CACHE_VERSION = 2
        CACHE_TTL = 10.minutes
        UNOFFERED_CATEGORIES = [ McpToolCategories::CUSTOM, McpToolCategories::OTHER ].map(&:to_s).freeze

        attr_reader :decision

        def score(agent)
          score_all([ agent ]).fetch(agent)
        end

        def score_all(candidates)
          @decision = decide(candidates)
          candidates.index_with { |agent| @decision.score_for(agent) }
        end

        # Registered tool categories the agent's tools fall in, as strings: the
        # complete set, not the truncated list shown to the judge.
        def self.categories_for(agent)
          AgentProfile.for(agent).categories - UNOFFERED_CATEGORIES
        end

        # Tools and operator labels the agent's machine reported; empty when
        # its gateway reported nothing or it does not run through one.
        def self.runtime_features_for(agent)
          AgentProfile.for(agent).runtime_features
        end

        private

        def decide(candidates)
          comment = triggering_comment
          return RoutingDecision.failure("no triggering comment", latency_ms: 0, fresh: false) unless comment

          key = cache_key(comment, candidates)
          cached = Rails.cache.read(key)
          return RoutingDecision.from_cache(cached) if cached

          decision = ask(comment, candidates)
          Rails.cache.write(key, decision.to_h.except(:fresh), expires_in: CACHE_TTL)
          decision
        end

        def ask(comment, candidates)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          result = RoutingJudge.new(creative: comment.creative, topic_id: comment.topic_id)
                               .judge(RoutingInput.new(comment).to_h, **choices(candidates))
          RoutingDecision.from_judgment(result, agent_ids: candidates.map(&:id), latency_ms: elapsed_ms(started))
        rescue StandardError => e
          Rails.logger.warn("[RelevanceScorers::Jev] judge failed for comment #{comment.id}: #{e.class}: #{e.message}")
          RoutingDecision.failure("#{e.class}: #{e.message}", latency_ms: elapsed_ms(started))
        end

        # What the judge may choose from: the candidates, and the tool
        # categories and machine tools or labels found among them.
        def choices(candidates)
          {
            options: candidates.to_h { |agent| [ RoutingDecision.option_key(agent.id), AgentProfile.for(agent).as_judge_option ] },
            categories: candidates.flat_map { |agent| self.class.categories_for(agent) }.uniq.sort,
            runtime_features: candidates.flat_map { |agent| self.class.runtime_features_for(agent) }.uniq.sort
          }
        end

        def triggering_comment
          id = @context.dig("comment", "id")
          id && Comment.find_by(id: id)
        end

        def cache_key(comment, candidates)
          ids = candidates.map(&:id).sort.join(",")
          [ "collavre/orchestration/jev_routing", CACHE_VERSION, comment.id, Digest::SHA256.hexdigest(ids) ].join("/")
        end

        def elapsed_ms(started)
          ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
        end
      end
    end
  end
end
