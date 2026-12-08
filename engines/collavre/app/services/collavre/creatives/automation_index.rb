# frozen_string_literal: true

module Collavre
  module Creatives
    # Automation indicators of tree rows, resolved for a batch of rows in a
    # fixed number of queries (none per row):
    #
    # * +rule_count+ — the ⚡ badge: workflow rules reachable from the contexts
    #   the row links itself (inherited contexts show no badge). Mirrors the
    #   rule resolver's walk: a linked rule counts itself, a linked document
    #   counts the rules in its subtree, skipping archived branches and never
    #   looking below a rule; disabled contexts and the row itself are left out.
    # * +loop+ — the `🔄 3/10` indicator: the row's most relevant live loop run
    #   (active first, then the most recently updated) of the row or its origin.
    #
    # #payload_for returns nil for rows without either.
    class AutomationIndex
      RULE_KIND = "workflow_rule"
      # Rules below +start+, or +start+ itself when it is a rule, that the
      # resolver reaches: no archived node or other rule sits between +start+
      # (included, so nothing below a linked rule counts) and the rule.
      RULES_SQL = <<~SQL.squish
        SELECT h.ancestor_id, r.id FROM creative_hierarchies h
        INNER JOIN creatives r ON r.id = h.descendant_id
        WHERE h.ancestor_id IN (:starts) AND r.archived_at IS NULL AND r.data ->> 'kind' = :rule
          AND NOT EXISTS (
            SELECT 1 FROM creative_hierarchies up
            INNER JOIN creatives a ON a.id = up.ancestor_id
            INNER JOIN creative_hierarchies inside
              ON inside.descendant_id = a.id AND inside.ancestor_id = h.ancestor_id
            WHERE up.descendant_id = r.id AND up.generations > 0
              AND (a.archived_at IS NOT NULL OR a.data ->> 'kind' = :rule)
          )
      SQL

      # Loop summary shown by tree rows and the chat run chip.
      def self.loop_summary(run)
        {
          state: run.state,
          iteration: run.iteration,
          max: run.max,
          source: run.source,
          agent_name: run.agent&.name
        }
      end

      # context id => number of workflow rules the resolver reaches from that
      # context (the chat context bar marks such contexts with ⚡). Contexts
      # that are archived or reach no rule are left out.
      def self.context_rule_counts(context_ids)
        new([]).context_rule_counts(context_ids)
      end

      def initialize(creatives)
        @creatives = Array(creatives)
        @origins = @creatives.to_h { |creative| [ creative.id, creative.effective_origin(Set.new) ] }
      end

      def payload_for(creative)
        origin = @origins[creative.id] || creative.effective_origin(Set.new)
        rule_count = rule_ids_by_origin.fetch(origin.id, []).size
        run = primary_run(creative, origin)
        return if rule_count.zero? && run.nil?

        { rule_count: rule_count, loop: run && self.class.loop_summary(run) }
      end

      def context_rule_counts(context_ids)
        starts = context_start_ids(Array(context_ids).uniq)
        rules = rules_by_start(starts.values.uniq)
        starts.filter_map { |id, start| [ id, rules[start].size ] if rules.key?(start) }.to_h
      end

      private

      def primary_run(creative, origin)
        runs = runs_by_creative.values_at(creative.id, origin.id).compact.flatten.uniq
        runs.min_by do |run|
          [ LoopState::ACTIVE_STATES.include?(run.state) ? 0 : 1, -run.updated_at.to_f, -run.id ]
        end
      end

      def runs_by_creative
        @runs_by_creative ||= begin
          ids = (@origins.keys + @origins.values.map(&:id)).uniq
          LoopRun.live.where(creative_id: ids).includes(:agent).group_by(&:creative_id)
        end
      end

      # origin id => rule ids reachable from the origin's own active contexts.
      def rule_ids_by_origin
        @rule_ids_by_origin ||= begin
          contexts = active_own_context_ids
          starts = context_start_ids(contexts.values.flatten.uniq)
          rules = rules_by_start(starts.values.uniq)
          contexts.to_h do |origin_id, ids|
            reachable = ids.filter_map { |id| starts[id] } - [ origin_id ]
            [ origin_id, reachable.flat_map { |start| rules.fetch(start, []) }.uniq ]
          end
        end
      end

      # origin id => own context ids minus disabled ones (own or inherited)
      # and the row itself. Origins without own contexts are left out.
      def active_own_context_ids
        linking = @origins.values.uniq(&:id).select { |origin| origin.linked_context_ids.any? }
        return {} if linking.empty?

        inherited = inherited_disabled_ids(linking.map(&:id))
        linking.to_h do |origin|
          disabled = origin.disabled_context_ids + inherited.fetch(origin.id, [])
          [ origin.id, origin.linked_context_ids - disabled - [ origin.id ] ]
        end
      end

      # Disabled context ids of each origin's ancestors (one query).
      def inherited_disabled_ids(origin_ids)
        Creative.joins("INNER JOIN creative_hierarchies h ON h.ancestor_id = creatives.id")
                .where("h.descendant_id IN (?) AND h.generations > 0", origin_ids)
                .select("creatives.*", "h.descendant_id AS automation_descendant_id")
                .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |ancestor, map|
          map[ancestor.automation_descendant_id.to_i].concat(ancestor.disabled_context_ids)
        end
      end

      # context id => effective origin id of the active context creative.
      def context_start_ids(context_ids)
        return {} if context_ids.empty?

        contexts = Creative.active.where(id: context_ids).to_a
        OriginChainPreloader.preload(contexts)
        contexts.each_with_object({}) do |context, map|
          origin = context.effective_origin(Set.new)
          map[context.id] = origin.id if origin.archived_at.nil?
        end
      end

      def rules_by_start(start_ids)
        return {} if start_ids.empty?

        sql = ActiveRecord::Base.sanitize_sql_array([ RULES_SQL, { starts: start_ids, rule: RULE_KIND } ])
        Creative.connection.select_rows(sql).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(start, rule), map|
          map[start.to_i] << rule.to_i
        end
      end
    end
  end
end
