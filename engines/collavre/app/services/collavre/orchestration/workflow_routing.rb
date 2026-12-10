# frozen_string_literal: true

module Collavre
  module Orchestration
    # The workflow tier before topic assignment and agent defaults.
    # An empty decision is exclusive; only a missing rule falls back.
    #
    # Matched rules always route. A responder rule without agent_ids is an
    # "auto" rule: the rule still owns the execution (instruction, record,
    # chain), but its responders come from ordinary routing — the topic
    # primary agent, then routing expressions. When ordinary routing yields
    # nobody, the decision stays empty and admission seals the execution as
    # no_eligible_agent, except for a rule on a rule-only event, which then
    # falls back to an agent shared on the event's creative: a write agent
    # of the new child's parent for child_added (Drop Trigger's responder),
    # otherwise a write agent, then a feedback one, of the event creative
    # itself (creative_completed, github_pr_*).
    #
    # Rule-only events (child_added, creative_completed, github_pr_*) never
    # fall back to ordinary routing when no rule matches.
    module WorkflowRouting
      attr_reader :workflow_rule, :workflow_snapshot

      private

      def match_with_workflow
        # Session pins identify the registered client, not an optional responder.
        return match_without_workflow if matched_topic&.session_id.present?

        result = match_by_workflow
        @workflow_rule = @matched_workflow_rule
        @workflow_snapshot = @workflow_resolver&.snapshot_for(@workflow_rule&.creative_id)
        return result if result

        rule_only_event? ? [] : match_without_workflow
      end

      def rule_only_event?
        SystemEvents::Vocabulary.rule_only?(@context["event_name"])
      end

      def match_without_workflow
        match_by_primary_agent || match_by_expression
      end

      def match_by_workflow
        conditions = Workflow::Conditions.new({}, @context)
        rule = workflow_rules.find do |candidate|
          candidate.event_name == @context["event_name"] &&
            conditions.match?(candidate.conditions, rule_id: candidate.creative_id,
              anchor_id: @workflow_resolver&.anchor_for(candidate.creative_id))
        end
        @matched_workflow_rule = rule
        return nil unless rule
        return [] unless rule.responder?

        agents = rule.auto? ? auto_agents : workflow_agents(rule)
        if agents.empty?
          Rails.logger.warn("[Matcher] workflow_no_eligible_responder rule_id=#{rule.creative_id}")
        end
        agents
      end

      def auto_agents
        agents = match_without_workflow
        fallback_id = @context.dig("parent", "id") || @context.dig("creative", "id")
        return agents unless agents.empty? && fallback_id && rule_only_event?

        agent = fallback_agent(@records.find(Creative, fallback_id))
        agent && has_creative_permission?(agent) ? [ agent ] : []
      end

      # A write agent first. child_added stops there: its responder builds
      # under the parent (Drop Trigger). An event on the creative itself also
      # accepts an agent with feedback, all ordinary routing asks for, or a
      # tree whose agents only hold feedback would never run an auto rule.
      def fallback_agent(creative)
        return unless creative

        agent = creative.find_ai_agent(:write, capability: :chat)
        agent || (creative.find_ai_agent(:feedback, capability: :chat) unless @context.key?("parent"))
      end

      def workflow_agents(rule)
        User.where(id: rule.agent_ids).order(:id).select do |agent|
          agent.ai_user? && routable?(agent)
        end
      end

      def workflow_rules
        @workflow_rules ||= begin
          @workflow_resolver ||= Workflow::Resolver.new(@context)
          @workflow_resolver.rules
        end
      end
    end
  end
end
