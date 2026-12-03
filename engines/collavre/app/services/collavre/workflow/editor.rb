# frozen_string_literal: true

module Collavre
  module Workflow
    # Presents a rule's authoring data only; dispatch still applies the target's permissions.
    class Editor
      def initialize(rule, user)
        @rule = rule
        @user = user
      end

      def rule_json
        parsed, errors = Rule.parse(@rule, validate_liquid: true)
        {
          id: @rule.id, description: @rule.description,
          rule: @rule.data["workflow_rule"], errors: errors,
          valid: parsed.present?, warnings: rule_warnings(parsed),
          can_manage: manageable?
        }
      end

      # The rule plus what the inline panel offers: events with their sources
      # and the agents this user may pick.
      def as_json(*)
        rule_json.merge(
          events: SystemEvents::Vocabulary.names.map do |name|
            { name: name, sources: SystemEvents::Vocabulary.fetch(name).sources }
          end,
          agents: visible_agents.order(:name, :id).map { |agent| { id: agent.id, name: agent.name } }
        )
      end

      private

      def rule_warnings(rule)
        return [ I18n.t("collavre.workflow.runtime.non_emitting") ] if rule&.emits.present? && !rule.responder?
        return [] unless rule&.responder?

        visible = visible_agents(rule.agent_ids).index_by(&:id)
        rule.agent_ids.flat_map do |id|
          agent = visible[id]
          next [ I18n.t("collavre.workflow.editor.agent_unavailable") ] unless agent
          next [] if @rule.has_permission?(agent, :feedback)

          [ I18n.t("collavre.workflow.editor.agent_cannot_respond_here") ]
        end.uniq
      end

      def visible_agents(ids = nil)
        owned_or_searchable = User.accessible_ai_agents_for(@user)
        shared = User.mentionable_for(@rule).ai_agents
        agents = owned_or_searchable.or(shared).chat_capable
        ids ? agents.where(id: ids) : agents
      end

      # Saving needs admin on the rule and on the document that holds it.
      def manageable?
        ids = [ @rule.id, @rule.parent_id ].compact
        Creatives::PermissionFilter.new(user: @user).readable_ids(ids, min_permission: :admin).size == 2
      end
    end
  end
end
