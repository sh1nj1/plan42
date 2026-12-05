# frozen_string_literal: true

module Collavre
  module Orchestration
    # Arbiter decides which agents will actually respond from the qualified candidates.
    # This implements "floor control" - preventing multiple agents from responding simultaneously.
    #
    # Strategies:
    # - all: All candidates respond (original behavior)
    # - primary_first: Primary agent responds, others only if primary unavailable
    # - round_robin: Rotate between agents for each message
    # - bid: Select agent based on relevance score (RelevanceScorer.default)
    # - jev_bid: The Jev routing judge picks the responder or nobody, falling
    #   back to bid when unsure or unavailable (see JevBid)
    #
    class Arbiter
      # Default confidence threshold for bid strategy
      DEFAULT_CONFIDENCE_THRESHOLD = 0.3
      def initialize(context, policy_resolver: nil, records: nil)
        @context = context
        @policy_resolver = policy_resolver || PolicyResolver.new(context)
        @records = records || DispatchRecords.new
      end

      # Select which agents will respond from the candidates
      # @param candidates [Array<User>] Qualified agents from Matcher
      # @return [Array<User>] Agents that will actually respond
      def select(candidates, commit: true)
        return [] if candidates.empty?

        # Review feedback is forced routing: the Matcher already restricts candidates
        # to the quoted comment's author, the sole agent ReviewHandler will accept.
        # Floor-control arbitration (bid scoring, round_robin) among a forced single
        # recipient is meaningless, and a low bid score must not drop it (e.g. bid
        # strategy with bid_fallback_enabled: false) or the Review button no-ops.
        return candidates if review_message?

        # Mentions are forced routing too: the Matcher already narrowed candidates
        # to the @mentioned agents. Arbitration must not second-guess it —
        # with a topic primary agent pinned, arbitration_strategy is
        # "primary_first", and a mention of any OTHER agent would otherwise be
        # dropped for not being the primary. Explicitly inviting a second agent
        # into a pinned topic is exactly the escape hatch the pin needs.
        return candidates if mention_routed?

        strategy = @policy_resolver.arbitration_strategy
        selected = apply_strategy(strategy, candidates)

        # Apply max_responders limit if set
        max = @policy_resolver.max_responders
        selected = selected.take(max) if max.present? && max.positive?

        commit_selection! if commit
        selected
      end

      def commit_selection!
        pending = @pending_round_robin
        return unless pending

        Rails.cache.write(pending.first, pending.second, expires_in: 24.hours)
        @pending_round_robin = nil
      end

      private

      # True when the triggering comment is review feedback (mirrors Matcher's
      # review-author routing), so arbitration can be bypassed for forced routing.
      def review_message?
        comment_id = @context.dig("comment", "id") || @context.dig(:comment, :id)
        return false unless comment_id

        @records.find(Comment, comment_id)&.review_message? || false
      end

      # True when the Matcher routed by @mention (mirrors Matcher#match_by_mention).
      # Only an AI mention produces candidates; a mention naming nobody but humans
      # yields [] and never reaches the Arbiter.
      #
      # Reads the mentions through the same ContextBuilder reader the Matcher
      # uses: asked separately, the two would drift, and this side losing sight
      # of a mention re-imposes the arbitration the mention exists to escape —
      # in a pinned topic, primary_first would drop every non-primary agent that
      # was explicitly invited.
      def mention_routed?
        ids = SystemEvents::ContextBuilder.mentioned_ids_in(@context)
        return false if ids.empty?

        User.where(id: ids).any?(&:ai_user?)
      end

      def apply_strategy(strategy, candidates)
        case strategy
        when "all"
          strategy_all(candidates)
        when "primary_first"
          strategy_primary_first(candidates)
        when "round_robin"
          strategy_round_robin(candidates)
        when "bid"
          strategy_bid(candidates)
        when "jev_bid"
          JevBid.new(@context, policy_resolver: @policy_resolver, fallback: method(:strategy_bid)).call(candidates)
        else
          # Unknown strategy, default to all
          Rails.logger.warn("[Arbiter] Unknown strategy '#{strategy}', falling back to 'all'")
          strategy_all(candidates)
        end
      end

      # All candidates respond
      def strategy_all(candidates)
        candidates
      end

      # Primary agent responds. With no primary configured at all this degrades to
      # "one candidate, not all" — the historical meaning of the bare
      # primary_first policy.
      def strategy_primary_first(candidates)
        primary_id = @policy_resolver.primary_agent_id
        return candidates.take(1) if primary_id.blank?

        primary = candidates.find { |agent| agent.id == primary_id }
        return [ primary ] if primary

        # The primary is unavailable (no feedback permission, inbox-confined, or
        # a stale id). What that means depends on where the primary came from:
        #
        # - A topic-column assignment is EXCLUSIVE. Stay silent: promoting an
        #   arbitrary other agent is precisely the interloper the assignment
        #   exists to keep out of the topic. (Mention- and review-routed
        #   candidates bypass arbitration and never reach here.)
        # - A policy-level primary_agent_id is only a PREFERENCE — the admin
        #   reference defines primary_first as "primary agent responds first,
        #   others only if unavailable". Keep that fallback intact so an
        #   unassigned topic behaves exactly as it did before topic pinning.
        return [] if @policy_resolver.topic_primary_agent_id.present?

        candidates.take(1)
      end

      # Rotate between agents using Rails cache for state
      def strategy_round_robin(candidates)
        return candidates.take(1) if candidates.size <= 1

        topic_id = @context.dig("topic", "id")
        return candidates.take(1) if topic_id.blank?

        # Sort candidates by id for consistent ordering
        sorted_candidates = candidates.sort_by(&:id)

        # Get last responder from cache
        cache_key = "orchestrator:round_robin:topic:#{topic_id}"
        last_responder_id = Rails.cache.read(cache_key)

        # Find next agent in rotation
        selected = if last_responder_id.present?
                     find_next_in_rotation(sorted_candidates, last_responder_id)
        else
                     sorted_candidates.first
        end

        @pending_round_robin = [ cache_key, selected.id ]

        [ selected ]
      end

      def find_next_in_rotation(candidates, last_responder_id)
        last_index = candidates.find_index { |a| a.id == last_responder_id }

        if last_index.nil?
          # Last responder not in current candidates, start from beginning
          candidates.first
        else
          # Get next agent, wrapping around to beginning
          next_index = (last_index + 1) % candidates.size
          candidates[next_index]
        end
      end

      # Select agent based on relevance/expertise scoring (see RelevanceScorer).
      # Returns highest scoring agent if above threshold, otherwise empty
      def strategy_bid(candidates)
        threshold = @policy_resolver.confidence_threshold || DEFAULT_CONFIDENCE_THRESHOLD
        scorer = RelevanceScorer.default.new(@context, policy_resolver: @policy_resolver)

        scored = scorer.score_all(candidates).map { |agent, score| { agent: agent, score: score } }

        # Sort by score descending; equal scores keep the candidates' order
        scored.sort_by!.with_index { |s, index| [ -s[:score], index ] }

        # Return highest scoring agent if above threshold
        best = scored.first
        if best[:score] >= threshold
          [ best[:agent] ]
        else
          # No agent meets threshold - return empty or fallback to first
          # Based on policy, could return first candidate as fallback
          @policy_resolver.bid_fallback_enabled? ? [ candidates.first ] : []
        end
      end
    end
  end
end
