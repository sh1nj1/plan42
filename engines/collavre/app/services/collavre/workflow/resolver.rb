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
    # At most MAX_NODES nodes are walked and MAX_RULES valid rules kept.
    #
    # The first matching rule wins, so the returned order is priority.
    class Resolver
      MAX_RULES = 200
      MAX_NODES = 2_000
      RULE_KIND = "workflow_rule"
      MAX_DEPTH = 256
      # Fixed-width "sequence, id" segment; paths sort in DFS pre-order.
      # Sequences are offset so negative values keep their order.
      SEQUENCE_OFFSET = 100_000_000_000
      SORT_KEY = <<~SQL.squish
        substr('0000000000000' || CAST(COALESCE(c.sequence, 0) + #{SEQUENCE_OFFSET} AS TEXT),
               length(CAST(COALESCE(c.sequence, 0) + #{SEQUENCE_OFFSET} AS TEXT)) + 1) ||
        substr('0000000000000' || CAST(c.id AS TEXT), length(CAST(c.id AS TEXT)) + 1)
      SQL
      # Follows current parent pointers (not closure rows), skips archived
      # nodes with their subtrees and never descends below a rule.
      SUBTREE_SQL = <<~SQL.squish
        WITH RECURSIVE walk (id, kind, depth, path) AS (
          SELECT c.id, c.data ->> 'kind', 1, #{SORT_KEY}
          FROM creatives c WHERE c.parent_id = :start AND c.archived_at IS NULL
          UNION ALL
          SELECT c.id, c.data ->> 'kind', walk.depth + 1, walk.path || #{SORT_KEY}
          FROM creatives c INNER JOIN walk ON c.parent_id = walk.id
          WHERE c.archived_at IS NULL AND COALESCE(walk.kind, '') <> :rule AND walk.depth < :max_depth
        )
        SELECT id, depth, kind FROM walk ORDER BY path LIMIT :limit
      SQL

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

      # The creative whose own context list linked the start point that
      # contributed +rule_id+: the target's origin or one of its ancestors.
      def anchor_for(rule_id)
        rule_creatives
        @rule_anchors[rule_id]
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
        @start_anchors = {}
        @start_points = ids.filter_map do |id|
          start = indexed[id]&.effective_origin(Set.new)
          next unless start && start.archived_at.nil? && !@excluded_context_ids.include?(start.id)
          next if @start_anchors.key?(start.id)

          @start_anchors[start.id] = anchor_of(id)
          start
        end
      end

      # Walks the preloaded origin -> ancestor chain to the nearest creative
      # listing +context_id+ itself.
      def anchor_of(context_id)
        node = @origin
        seen = Set.new
        while node && seen.add?(node.id)
          return node.id if node.context_ids.include?(context_id)

          node = node.parent
        end
      end

      def active_context_ids
        creative = Creative.find_by(id: @context.dig("creative", "id"))
        return [] unless creative

        @origin = origin = ContextPreloader.preload(creative)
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
        @rule_anchors = {}
        @budget = MAX_NODES
        start_points.each do |start|
          next if @visited.include?(start.id)
          break warn_truncated if @budget.zero?

          @anchor_id = @start_anchors[start.id]
          start.workflow_rule? ? visit_rule_start(start) : walk_subtree(start)
        end
        @rule_ids
      end

      def visit_rule_start(start)
        @visited << start.id
        @budget -= 1
        add_rule(start.id)
      end

      def add_rule(id)
        @rule_ids << id
        @rule_anchors[id] = @anchor_id
      end

      # One query per start point returns the subtree already in DFS pre-order,
      # so the node cap truncates the end of the priority order, never the
      # middle. Rows come in DFS order with their depth, so a node reached
      # earlier is skipped together with the following deeper rows (its subtree).
      def walk_subtree(start)
        @visited << start.id
        @budget -= 1
        skip_below = nil
        subtree_rows(start.id).each do |id, depth, kind|
          next if skip_below && depth > skip_below

          skip_below = nil
          next skip_below = depth if @visited.include?(id)
          return warn_truncated if @budget.zero?

          @visited << id
          @budget -= 1
          add_rule(id) if kind == RULE_KIND
        end
      end

      # Skipped rows lie under already visited nodes, so the visited count
      # bounds how many extra rows are needed beyond the budget.
      def subtree_rows(start_id)
        Creative.connection.select_rows(
          Creative.sanitize_sql([ SUBTREE_SQL, { start: start_id, rule: RULE_KIND, max_depth: MAX_DEPTH,
                                                 limit: @budget + @visited.size } ])
        ).map { |id, depth, kind| [ id.to_i, depth.to_i, kind ] }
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
