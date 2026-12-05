# frozen_string_literal: true

module Collavre
  module Orchestration
    # Hard filters applied by server code before an AI judge chooses among
    # candidates (the `jev_bid` arbitration strategy). The judge only ever sees
    # agents that could actually run this turn right now.
    #
    # Scoped to that strategy on purpose. The Matcher already drops agents
    # without online evidence (AgentLiveness#agent_online?, which also reads a
    # closed quota window as offline), but an agent whose quota probe is still
    # in flight passes it, and under the existing strategies the Scheduler
    # suspends that turn and TaskResumer resumes it later. Filtering here for
    # every strategy would drop work that is queued today; a judge, by
    # contrast, should pick someone who can answer now. The checks that overlap
    # the Matcher are repeated so each exclusion carries an explicit reason for
    # the routing decision log.
    #
    # Creative permission is not checked here: every Matcher routing path
    # already requires :feedback permission on the creative
    # (Matcher#has_creative_permission?), and candidates come from the Matcher.
    #
    #   result = CandidateFilter.new.call(candidates)
    #   result.kept        # => [#<User id: 3>]
    #   result.rejections  # => { 5 => :quota_blocked, 9 => :gateway_unauthenticated }
    class CandidateFilter
      Result = Data.define(:kept, :rejections)

      # Pass the live Claude Channel agent ids when the caller already has them
      # (the Matcher computes the same set); otherwise they are read once.
      def initialize(live_claude_agent_ids: nil)
        @live_claude_agent_ids = live_claude_agent_ids
      end

      def call(agents)
        kept = []
        rejections = {}
        agents.each do |agent|
          reason = rejection_reason(agent)
          reason ? rejections[agent.id] = reason : kept << agent
        end
        Result.new(kept: kept.freeze, rejections: rejections.freeze)
      end

      # nil when the agent may be offered to the judge, otherwise the first
      # reason it may not. Checked most specific first, so the decision log
      # names the cause rather than its symptom (a quota block and a logged-out
      # gateway engine both also read as offline).
      def rejection_reason(agent)
        return :not_agent unless agent.ai_user?
        return :quota_exhausted if agent.quota_retry_exhausted?
        return :quota_blocked if Quota::Recovery.blocked?(agent)

        gateway_reason(agent) || (:offline unless online?(agent))
      end

      private

      # A gateway-backed agent spends one engine's credential on the proxy.
      # gateway_online? folds both cases into one boolean; split them so an
      # unreachable host and a logged-out engine are told apart.
      def gateway_reason(agent)
        return unless agent.cli_proxy_agent?

        gateway = agent.agent_gateway
        return :gateway_unreachable unless gateway.health_reachable?

        engine = CliProxy::AdapterEngine.for_model(agent.llm_model)
        :gateway_unauthenticated unless gateway.health_serves_engine?(engine)
      end

      def online?(agent)
        live_ids = live_claude_agent_ids if agent.claude_channel_agent?
        agent.agent_online?(live_claude_agent_ids: live_ids)
      end

      def live_claude_agent_ids
        @live_claude_agent_ids ||= AgentSubscription.live.pluck(:agent_id)
      end
    end
  end
end
