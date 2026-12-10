# frozen_string_literal: true

module Collavre
  module Creatives
    # The chat context bar of a creative: its linked contexts in order, with
    # whether each is a system context, inherited, order-locked, disabled,
    # removable by this user (system contexts only: a person with write access,
    # on the creative that registered it), and how many workflow rules it holds
    # (the bar marks those with ⚡).
    class ContextList
      def initialize(creative, user)
        @creative = creative.effective_origin(Set.new)
        @user = user
      end

      def as_json(*)
        {
          contexts: contexts,
          can_manage: @creative.has_permission?(@user, :admin),
          disabled_self_context: Hash(@creative.data)["disabled_self_context"] == true
        }
      end

      # Whether +user+ may take system contexts off +creative+ (an origin).
      def self.system_context_remover?(creative, user)
        user.present? && !user.ai_user? && creative.has_permission?(user, :write)
      end

      private

      def contexts
        ids = @creative.ordered_context_ids
        own_ids = @creative.linked_context_ids
        system_ids = @creative.effective_system_context_ids
        removable_ids = self.class.system_context_remover?(@creative, @user) ? @creative.system_context_ids : []
        locked_ids = @creative.inherited_ordered_context_ids
        disabled_ids = @creative.effective_disabled_context_ids
        rule_counts = AutomationIndex.context_rule_counts(ids)
        by_id = Creative.where(id: ids).index_by(&:id)

        by_id.values_at(*ids).compact.map do |context|
          id = context.id
          { id: id, description: context.creative_snippet, inherited: !own_ids.include?(id),
            system: system_ids.include?(id), order_locked: locked_ids.include?(id),
            removable: removable_ids.include?(id), disabled: disabled_ids.include?(id), rule_count: rule_counts.fetch(id, 0) }
        end
      end
    end
  end
end
