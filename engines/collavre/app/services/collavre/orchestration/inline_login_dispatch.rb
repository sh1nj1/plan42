# frozen_string_literal: true

module Collavre
  module Orchestration
    module InlineLoginDispatch
      def self.eligible?(agent, event_name, context)
        return false unless event_name == "comment_created" && context && agent.cli_proxy_agent?
        return false if Quota::Recovery.window_blocked?(agent) || Workflow::DispatchIdentity.valid?(context, agent.id)

        gateway = agent.agent_gateway
        engine = CliProxy::AdapterEngine.for_model(agent.llm_model)
        return false unless gateway.health_reachable? && !gateway.health_serves_engine?(engine)

        ids = [ context.dig("comment", "id"), *Array(context[TaskCoalescer::PAYLOAD_KEY]) ].compact
        AiAgent::MergedTriggerComments.in_turn(ids, context).includes(:user).any? do |comment|
          comment.user && !comment.user.ai_user? && MentionParser.resolve_all_users(comment.content).include?(agent)
        end
      end
    end
  end
end
