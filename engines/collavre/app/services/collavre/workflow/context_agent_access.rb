# frozen_string_literal: true

module Collavre
  module Workflow
    # Agents named by the workflow rules a creative reaches through its context
    # bar that cannot respond on that creative (no feedback permission there).
    # A rule only applies where a creative uses it as a context, so this is
    # checked when contexts are added, and the user may grant the access.
    class ContextAgentAccess
      def initialize(creative, user, context_ids: nil)
        @creative = creative.effective_origin(Set.new)
        @user = user
        @context_ids = context_ids
      end

      # Agents the user may share, in name order.
      def missing_agents
        ids = rule_agent_ids
        return [] if ids.empty?

        blocked = denied_by_ancestor(ids)
        User.accessible_ai_agents_for(@user).where(id: ids)
            .reject { |agent| blocked.include?(agent.id) || @creative.has_permission?(agent, :feedback) }
      end

      def summaries
        missing_agents.map { |agent| { id: agent.id, name: agent.display_name } }
      end

      # Shares the creative with feedback permission to the requested agents
      # that are still missing it. Returns the granted agents.
      def grant(agent_ids)
        requested = Array(agent_ids).map(&:to_i)
        missing_agents.select { |agent| requested.include?(agent.id) }.each do |agent|
          share = CreativeShare.find_or_initialize_by(creative: @creative, user: agent)
          share.update!(permission: :feedback, shared_by: @user)
        end
      end

      private

      # Agents whose closest relevant ancestor share is no_access cannot be
      # shared here, as in CreativeSharesController#create.
      def denied_by_ancestor(agent_ids)
        ancestor_ids = @creative.ancestors.pluck(:id)
        relevant = CreativeShare.where(creative_id: ancestor_ids, user_id: agent_ids)
                                .where("permission >= ? or permission = ?", CreativeShare.permissions[:feedback], CreativeShare.permissions[:no_access])
        relevant.group_by(&:user_id).filter_map do |user_id, shares|
          user_id if CreativeShare.closest_parent_share(ancestor_ids, shares).no_access?
        end
      end

      def rule_agent_ids
        return [] if @context_ids&.empty?

        context = { "creative" => { "id" => @creative.id } }
        Resolver.new(context, @context_ids).rules.select(&:responder?).flat_map(&:agent_ids).uniq
      end
    end
  end
end
