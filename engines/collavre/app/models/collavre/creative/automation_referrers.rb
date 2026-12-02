# frozen_string_literal: true

module Collavre
  class Creative < ApplicationRecord
    # Automation badges count the rules reachable from the contexts a creative
    # links (see Creatives::AutomationIndex). That count changes when a rule is
    # created, retyped, archived, moved or destroyed, or when a branch holding
    # rules is archived, moved or destroyed. The creatives linking the changed
    # node or one of its ancestors are then re-broadcast in the background, so
    # their ⚡ badges follow the rule tree without a reload.
    #
    # A creative's disabled contexts also apply to its descendants, so toggling
    # one re-broadcasts the descendants that link that context themselves.
    module AutomationReferrers
      extend ActiveSupport::Concern

      RULE_KIND = "workflow_rule"

      included do
        # Later saves in the same transaction reset saved_changes and closure
        # rows are rebuilt after this callback, so a save records the changed
        # nodes and their ancestor chains are resolved once on commit.
        after_save :capture_automation_referrer_change
        before_destroy :capture_automation_referrer_scope
        after_commit :refresh_automation_referrers
      end

      private

      def capture_automation_referrer_change
        capture_disabled_context_toggles
        return unless automation_rules_changed?

        @automation_referrer_nodes = (@automation_referrer_nodes || []) | [ id, saved_change_to_parent_id&.first ].compact
      end

      # Destroyed rows lose their closure rows, so the chain is read up front.
      def capture_automation_referrer_scope
        @automation_referrer_scope = self_and_ancestor_id_list(id) if subtree_holds_rule?
      end

      def refresh_automation_referrers
        scope = Array(@automation_referrer_scope) | Array(@automation_referrer_nodes).flat_map { |node| self_and_ancestor_id_list(node) }
        @automation_referrer_scope = @automation_referrer_nodes = nil
        AutomationReferrersRefreshJob.perform_later(scope) if scope.any?
        refresh_disabled_context_descendants
      end

      def capture_disabled_context_toggles
        return unless saved_change_to_data?

        before, after = saved_change_to_data.map { |data| data.is_a?(Hash) ? context_id_list(data["disabled_context_ids"]) : [] }
        @automation_disabled_toggles = Array(@automation_disabled_toggles) | (before - after) | (after - before)
      end

      def refresh_disabled_context_descendants
        toggled = Array(@automation_disabled_toggles)
        @automation_disabled_toggles = nil
        AutomationReferrersRefreshJob.perform_later(toggled, within: id) if toggled.any?
      end

      def automation_rules_changed?
        return workflow_rule? if previously_new_record?
        return true if rule_kind_changed?

        (saved_change_to_archived_at? || saved_change_to_parent_id?) && subtree_holds_rule?
      end

      def rule_kind_changed?
        return false unless saved_change_to_data?

        kinds = saved_change_to_data.map { |data| data.is_a?(Hash) ? data["kind"] : nil }
        kinds.uniq.size > 1 && kinds.include?(RULE_KIND)
      end

      def subtree_holds_rule?
        Creative.joins("INNER JOIN creative_hierarchies h ON h.descendant_id = creatives.id")
          .where("h.ancestor_id = ? AND creatives.data ->> 'kind' = ?", id, RULE_KIND).exists?
      end

      def self_and_ancestor_id_list(creative_id)
        Creative.connection.select_values(
          Creative.sanitize_sql([ "SELECT ancestor_id FROM creative_hierarchies WHERE descendant_id = ?", creative_id ])
        ).map(&:to_i)
      end
    end
  end
end
