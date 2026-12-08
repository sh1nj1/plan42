# frozen_string_literal: true

module Collavre
  module Workflow
    # Collects the workflow rules that apply to a context's creative.
    #
    # Start points are the creative's chat context bar entries in display order
    # (disabled entries and the creative itself excluded), each resolved to its
    # effective origin. Contexts are inherited along the creative's effective
    # origin, or for child_added along its placement. Each start point's
    # subtree is walked depth-first in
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
      # Children of one tree level, already ordered as they appear in DFS
      # pre-order: by the parent's pre-order position, then sequence and id.
      # The LIMIT bounds each level, so the database never expands more than
      # the node budget per level regardless of subtree size.
      LEVEL_SQL = <<~SQL.squish
        WITH frontier (pid, pos) AS (VALUES %<values>s)
        SELECT c.id, c.parent_id, c.data ->> 'kind' FROM creatives c
        INNER JOIN frontier ON frontier.pid = c.parent_id
        WHERE c.archived_at IS NULL
        ORDER BY frontier.pos, COALESCE(c.sequence, 0), c.id
        LIMIT :limit
      SQL

      # +context_ids+ limits the start points to those context entries, e.g.
      # contexts just added to the creative.
      def initialize(context, context_ids = nil)
        @context = context
        @only_context_ids = context_ids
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
          return node.id if node.linked_context_ids.include?(context_id)

          node = node.parent
        end
      end

      def active_context_ids
        target_id = @context.dig("creative", "id")
        # child_added is about where the creative was placed, so a linked
        # child resolves rules from its placement, as Drop Trigger did.
        creative = Creative.find_by(id: @context.dig("placement", "id") || target_id)
        return [] unless creative

        @origin = origin = ContextPreloader.preload(creative, placement: @context.key?("parent"))
        @excluded_context_ids = [ creative.id, origin.id, target_id ].uniq
        ids = origin.ordered_context_ids - origin.effective_disabled_context_ids - @excluded_context_ids
        @only_context_ids ? ids & @only_context_ids : ids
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

      # Walks the start point's subtree one level at a time. After each level
      # the known tree is put in DFS pre-order and cut at the remaining budget;
      # only kept non-rule nodes of the newest level are expanded. Each query
      # reads at most the budget, and the walk stops once the first budget
      # nodes of the pre-order are settled, so the cap truncates the end of the
      # priority order without expanding the rest of the subtree. Nodes reached
      # earlier (another start point or a cycle) are skipped with their subtree.
      def walk_subtree(start)
        @visited << start.id
        @budget -= 1
        subtree_nodes(start.id).each do |id, kind|
          @visited << id
          @budget -= 1
          add_rule(id) if kind == RULE_KIND
        end
        warn_truncated if @level_truncated
      end

      def subtree_nodes(start_id)
        @children = Hash.new { |hash, key| hash[key] = [] }
        @kinds = {}
        @level_truncated = false
        order = []
        frontier = [ start_id ]
        (1..MAX_DEPTH).each do |level|
          load_level(frontier)
          order, frontier = preorder(start_id, level)
          break if frontier.empty?
        end
        order
      end

      # Skipped rows lie under already visited nodes, so the visited count
      # bounds how many extra rows are needed beyond the budget.
      def load_level(frontier)
        limit = @budget + @visited.size
        values = frontier.each_with_index.map { |id, pos| "(#{Integer(id)}, #{pos})" }.join(", ")
        rows = Creative.connection.select_rows(
          Creative.sanitize_sql([ format(LEVEL_SQL, values: values), { limit: limit } ])
        )
        rows.each do |id, parent_id, kind|
          @children[parent_id.to_i] << id.to_i
          @kinds[id.to_i] = kind
        end
      end

      # Pre-order of the known tree cut at the budget, plus the kept non-rule
      # nodes at +level+, which form the next frontier (in pre-order).
      def preorder(start_id, level)
        @order = []
        @frontier = []
        @seen = Set.new
        collect(start_id, 0, level)
        [ @order, @frontier ]
      end

      def collect(parent_id, depth, level)
        @children.fetch(parent_id, []).each do |id|
          next if @seen.include?(id) || @visited.include?(id)
          return @level_truncated = true if @order.length >= @budget

          @seen << id
          @order << [ id, @kinds[id] ]
          next if @kinds[id] == RULE_KIND

          depth + 1 == level ? @frontier << id : collect(id, depth + 1, level)
        end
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
