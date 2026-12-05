module Collavre
module Creatives
  # Per-level batch answer to "which children does this node show?" for the
  # browse tree, replacing a per-node `children_with_permission` call.
  #
  # `index` resolves the full visible child list of a level with one plucked
  # scan plus one batched PermissionFilter; `load` materializes the rows only
  # for the nodes that actually render them (expanded, or a filter forcing the
  # subtree open). Nodes that stay collapsed only need presence, so
  # `index_presence` probes a few children per node instead of scanning them
  # all, keeping a collapsed node with 100k children as cheap as one with ten.
  # Both paths apply the same archive, permission and allow-list filters, so an
  # expand toggle can never open an empty branch or hide a reachable subtree —
  # a drift that would also leak the existence of children the user cannot see.
  #
  # Children of a linked shell live under its effective origin, so every lookup
  # resolves the shell to its origin first. Preload `:origin` on the level before
  # indexing it, or that resolution costs a query per shell.
  class ChildrenIndex
    # First probe size per origin; it doubles for origins whose probe was full
    # but entirely unreadable, so a hidden prefix costs O(log n) rounds.
    PRESENCE_PROBE_SIZE = 4
    # Origins per UNION ALL probe statement.
    PRESENCE_PROBE_BATCH = 100

    def initialize(user:, show_archived:, allowed_creative_ids: nil, candidate_limit: nil, candidate_ids: nil)
      @candidates = WorkspaceExpansionCandidates.new(limit: candidate_limit) if candidate_limit
      @candidate_ids = candidate_ids
      @user = user
      @show_archived = show_archived
      @allowed_creative_ids = allowed_creative_ids
      @child_ids_by_creative = {}
      @rows_by_child_id = {}
      @presence_by_creative = {}
    end

    # Scans a level. Only creatives not seen before cost anything, so the
    # recursive descent pays two queries per level, not per node.
    def index(creatives)
      pending = creatives.reject { |c| @child_ids_by_creative.key?(c.id) }
      return if pending.empty?

      origin_id_by_id = pending.to_h { |c| [ c.id, c.effective_origin.id ] }

      rows = candidate_rows(origin_id_by_id.values.uniq)

      visible_by_origin = visible_child_ids_by_origin(rows)
      pending.each do |creative|
        @child_ids_by_creative[creative.id] = visible_by_origin[origin_id_by_id[creative.id]] || []
      end
    end

    # Presence-only scan for nodes whose children will not render. A node
    # already indexed in full keeps its exact answer.
    def index_presence(creatives)
      pending = creatives.reject { |c| @child_ids_by_creative.key?(c.id) || @presence_by_creative.key?(c.id) }
      return if pending.empty?

      origin_id_by_id = pending.to_h { |c| [ c.id, c.effective_origin.id ] }
      present = present_origin_ids(origin_id_by_id.values.uniq)
      pending.each { |creative| @presence_by_creative[creative.id] = present.include?(origin_id_by_id[creative.id]) }
    end

    def has_children?(creative)
      return child_ids(creative).any? if @child_ids_by_creative.key?(creative.id)

      @presence_by_creative.fetch(creative.id, false)
    end

    # Materializes the child rows of `creatives` in a single query. Called only
    # for the nodes whose children actually render.
    def load(creatives)
      wanted = creatives.flat_map { |c| child_ids(c) }.uniq - @rows_by_child_id.keys
      return if wanted.empty?

      Creative.where(id: wanted).each { |child| @rows_by_child_id[child.id] = child }
    end

    # Sequence-ordered, permission- and archive-filtered children. Empty unless
    # `load` has materialized them.
    def children_for(creative)
      child_ids(creative).filter_map { |id| @rows_by_child_id[id] }
    end

    # Visible IDs without materializing rows, also used for path-specific cycle checks.
    def child_ids(creative)
      @child_ids_by_creative.fetch(creative.id, [])
    end

    private

    attr_reader :user, :show_archived, :allowed_creative_ids

    def candidate_rows(origin_ids)
      candidates = Creative.where(parent_id: origin_ids)
      candidates = candidates.where(archived_at: nil) unless show_archived
      candidates = candidates.where(id: @candidate_ids) if @candidate_ids
      candidates = candidates.order(:sequence, :id)
      return @candidates.rows(candidates, origin_ids) if @candidates

      candidates.pluck(:id, :parent_id)
    end

    # `rows` arrive in sequence order, so the per-origin lists inherit it.
    def visible_child_ids_by_origin(rows)
      visible = visible_child_ids(rows.map(&:first))

      rows.each_with_object({}) do |(child_id, origin_id), acc|
        (acc[origin_id] ||= []) << child_id if visible.include?(child_id)
      end
    end

    def visible_child_ids(ids)
      return Set.new if ids.empty?

      readable = PermissionFilter.new(user: user).readable_ids(ids)
      readable = readable.select { |id| allowed_creative_ids.include?(id.to_s) } if allowed_creative_ids
      readable.to_set
    end

    # Origins with at least one visible child. Each round probes the next few
    # children (keyset on id) of every unresolved origin; an origin drops out
    # once it shows a visible child or runs out of children.
    def present_origin_ids(origin_ids)
      present = Set.new
      cursor = origin_ids.index_with { 0 }
      size = PRESENCE_PROBE_SIZE
      until cursor.empty?
        rows_by_origin = probe_rows(cursor, size).group_by(&:last)
        visible = visible_child_ids(rows_by_origin.values.flatten(1).map(&:first))
        cursor = next_cursor(cursor, rows_by_origin, visible, present, size)
        size *= 2
      end
      present
    end

    def next_cursor(cursor, rows_by_origin, visible, present, size)
      cursor.keys.each_with_object({}) do |origin_id, remaining|
        rows = rows_by_origin.fetch(origin_id, [])
        if rows.any? { |(child_id, _)| visible.include?(child_id) }
          present << origin_id
        elsif rows.size == size
          remaining[origin_id] = rows.last.first
        end
      end
    end

    # One statement per batch: a LIMITed id-ordered seek per origin, so the
    # cost tracks the probe size rather than the number of children.
    def probe_rows(cursor, size)
      cursor.each_slice(PRESENCE_PROBE_BATCH).flat_map do |slice|
        sql = slice.each_with_index.map do |(origin_id, after_id), position|
          "SELECT id, parent_id FROM (#{probe_scope(origin_id, after_id, size).to_sql}) presence_probe_#{position}"
        end.join(" UNION ALL ")
        Creative.connection.select_rows(sql).map { |id, parent_id| [ id.to_i, parent_id.to_i ] }
      end.sort_by(&:first)
    end

    def probe_scope(origin_id, after_id, size)
      scope = Creative.where(parent_id: origin_id).where(Creative.arel_table[:id].gt(after_id))
      scope = scope.where(archived_at: nil) unless show_archived
      scope.order(:id).limit(size).select(:id, :parent_id)
    end
  end
end
end
