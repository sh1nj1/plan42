# frozen_string_literal: true

module Collavre
  module Workflow
    # Collects the workflow rules that apply to a context's creative.
    #
    # Start points are the creative's chat context bar entries in display order
    # (disabled entries and the creative itself excluded), each resolved to its
    # effective origin. Each start point's subtree is walked depth-first in
    # pre-order (node, then children by sequence and id), one start point after
    # another, so evaluation order equals the top-to-bottom visual order. A
    # start point that is itself a rule contributes just that rule, and the walk
    # never descends below a rule. Links inside a subtree are not followed.
    #
    # The first matching rule wins, so the returned order is priority.
    class Resolver
      MAX_RULES = 200
      MAX_NODES = 2_000
      RULE_KIND = "workflow_rule"

      def initialize(context)
        @context = context
      end

      def rules
        return @rules if defined?(@rules)

        @snapshots = {}
        parsed = rule_creatives.filter_map do |creative|
          @snapshots[creative.id] = snapshot(creative)
          Rule.from(creative)
        end
        log_warning("Discarded #{parsed.length - MAX_RULES} valid rules above the #{MAX_RULES}-rule limit") if parsed.length > MAX_RULES
        @rules = parsed.first(MAX_RULES)
      end

      def reachable_rule?(id)
        rule_creatives.any? { |creative| creative.id == id }
      end

      def snapshot_for(id)
        rules
        @snapshots[id]
      end

      # Effective origins of the active context bar entries, in display order.
      def start_point_ids
        start_points.map(&:id)
      end

      private

      def snapshot(creative)
        payload = creative.data&.dig("workflow_rule") if creative.data.is_a?(Hash)
        payload.deep_dup.merge("instruction" => creative.description.dup) if payload.is_a?(Hash)
      end

      def start_points
        return @start_points if defined?(@start_points)

        ids = active_context_ids
        indexed = Creative.active.where(id: ids).index_by(&:id)
        Creatives::OriginChainPreloader.preload(indexed.values)
        @start_points = ids.filter_map { |id| indexed[id]&.effective_origin(Set.new) }
          .select { |creative| creative.archived_at.nil? }
          .reject { |creative| @excluded_context_ids.include?(creative.id) }
          .uniq(&:id)
      end

      def active_context_ids
        creative = Creative.find_by(id: @context.dig("creative", "id"))
        return [] unless creative

        origin = ContextPreloader.preload(creative)
        @excluded_context_ids = [ creative.id, origin.id ]
        origin.ordered_context_ids - origin.effective_disabled_context_ids - @excluded_context_ids
      end

      def rule_creatives
        return @rule_creatives if defined?(@rule_creatives)

        rule_ids = traverse_start_points
        indexed = rule_ids.empty? ? {} : Creative.where(id: rule_ids).index_by(&:id)
        @rule_creatives = rule_ids.filter_map { |id| indexed[id] }
      end

      # Rule IDs in priority order; each rule counts once, at its first position.
      def traverse_start_points
        @visited = Set.new
        @rule_ids = []
        @budget = MAX_NODES
        start_points.each do |start|
          next if @visited.include?(start.id)
          break warn_truncated if @budget.zero?

          start.workflow_rule? ? visit_rule_start(start) : walk_subtree(start)
        end
        @rule_ids
      end

      def visit_rule_start(start)
        @visited << start.id
        @budget -= 1
        @rule_ids << start.id
      end

      # One closure-table query per start point; ordering happens in memory by
      # parent and sequence, so stale closure rows cannot reorder the walk.
      # Rows are taken shallowest first, so every loaded node's parent is loaded.
      def walk_subtree(start)
        children = subtree_rows(start.id).group_by { |row| row[1] }
        children.each_value { |rows| rows.sort_by! { |row| [ row[2] || 0, row[0] ] } }
        stack = [ [ start.id, false ] ]
        until stack.empty?
          id, rule = stack.pop
          next if @visited.include?(id)
          return warn_truncated if @budget.zero?

          @visited << id
          @budget -= 1
          next @rule_ids << id if rule

          stack.concat(children.fetch(id, []).reverse.map { |row| [ row[0], row[3] == RULE_KIND ] })
        end
      end

      def subtree_rows(start_id)
        Creative.active
          .joins("INNER JOIN creative_hierarchies ON creative_hierarchies.descendant_id = creatives.id")
          .where(creative_hierarchies: { ancestor_id: start_id })
          .where("creative_hierarchies.generations > 0")
          .order("creative_hierarchies.generations", :id)
          .limit(@budget)
          .pluck(:id, :parent_id, :sequence, Arel.sql("creatives.data ->> 'kind'"))
      end

      def warn_truncated
        return if @truncated

        @truncated = true
        log_warning("Stopped traversing context subtrees after the #{MAX_NODES}-node limit")
      end

      def log_warning(message)
        Rails.logger.warn("[Workflow::Resolver] #{message}")
      end
    end
  end
end
