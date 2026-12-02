module Collavre
module Creatives
  class FilterPipeline
    Result = Struct.new(
      :matched_ids,
      :allowed_ids,
      :progress_map,
      :overall_progress,
      keyword_init: true
    )

    # 필터 클래스 목록 - 순서대로 적용
    FILTERS = [
      Filters::ProgressFilter,
      Filters::TagFilter,
      Filters::SearchFilter,
      Filters::CommentFilter,
      Filters::ReactionFilter,
      Filters::CronFilter,
      Filters::DateFilter,
      Filters::AssigneeFilter
    ].freeze

    def initialize(user:, params:, scope:)
      @user = user
      @params = params
      @scope = scope
    end

    def call
      # Denied matches must not reveal readable ancestors or affect progress.
      matched_ids = filter_by_permission(apply_filters)
      return empty_result if matched_ids.empty?

      # 조상 포함
      allowed_ids = resolve_ancestors(matched_ids)

      # O(1) 권한 필터링
      allowed_ids = filter_by_permission(allowed_ids)

      progress_map, overall = calculate_progress(allowed_ids, matched_ids)

      Result.new(
        matched_ids: matched_ids.to_set,
        allowed_ids: allowed_ids.map(&:to_s).to_set,
        progress_map: progress_map,
        overall_progress: overall
      )
    end

    def any_filter_active?
      FILTERS.any? { |klass| klass.new(params: params, scope: scope, user: user).active? }
    end

    # Public: the raw filter/search matches, skipping ancestor + progress
    # resolution. Lets lightweight callers (the picker's flat search) avoid the
    # full-page work in #call when they only need the matched rows.
    def matched_ids
      apply_filters
    end

    # Public: the search match as a relation, but only when the flat search is
    # the *sole* active filter. Lets the picker order + window the matches in
    # SQL (via a subquery) instead of plucking every id into Ruby. Returns nil
    # when other filters are active — the matched set is then a Ruby
    # intersection of several filters, which has no single-relation form, so
    # callers must fall back to #matched_ids.
    def search_only_relation
      active = FILTERS
        .map { |klass| klass.new(params: params, scope: scope, user: user) }
        .select(&:active?)
      return nil unless active.size == 1 && active.first.is_a?(Filters::SearchFilter)

      active.first.matched_relation
    end

    private

    attr_reader :user, :params, :scope

    def apply_filters
      active_filters = FILTERS
        .map { |klass| klass.new(params: params, scope: scope, user: user) }
        .select(&:active?)

      # 필터가 없으면 전체 반환
      return scope.pluck(:id) if active_filters.empty?

      # 모든 필터의 교집합
      matched_sets = active_filters.map { |f| f.match.to_set }
      matched_sets.reduce(:&).to_a
    end

    def resolve_ancestors(matched_ids)
      ancestors = CreativeHierarchy
        .where(descendant_id: matched_ids)
        .pluck(:ancestor_id)

      all_related = (matched_ids + ancestors).uniq

      # Include Linked Creatives that reference any of these as origin
      # (so they appear as virtual parents in the tree)
      linked_to_related = Creative
        .where(origin_id: all_related)
        .pluck(:id)

      return all_related if linked_to_related.empty?

      # Also include ancestors of those Linked Creatives
      linked_ancestors = CreativeHierarchy
        .where(descendant_id: linked_to_related)
        .pluck(:ancestor_id)

      (all_related + linked_to_related + linked_ancestors).uniq
    end

    def filter_by_permission(ids)
      # O(1) 캐시 테이블 조회. no_access가 public share보다 우선.
      # Canonical batch permission logic lives in PermissionFilter so the picker
      # can reuse the exact same posture (see PermissionFilter).
      PermissionFilter.new(user: user).readable_ids(ids)
    end

    def calculate_progress(allowed_ids, matched_ids)
      return [ {}, 0.0 ] if allowed_ids.empty?

      matched_ids = progress_counted_ids(matched_ids)

      # Find "leaf-most" nodes: nodes that are NOT ancestors of other nodes in matched_ids
      # These are the relevant nodes for overall progress calculation
      superfluous_ancestors = CreativeHierarchy
        .where(ancestor_id: matched_ids.to_a, descendant_id: matched_ids.to_a)
        .where("generations > 0")
        .pluck(:ancestor_id)
        .uniq

      relevant_ids = matched_ids.to_a - superfluous_ancestors

      # Get progress values for all allowed creatives
      creatives = Creative.where(id: allowed_ids).includes(:origin)
      progress_values = creatives.to_h do |c|
        # Shell Creative uses origin's progress
        progress = c.origin_id.present? ? c.origin&.progress : c.progress
        [ c.id, progress || 0.0 ]
      end

      # Calculate overall progress from relevant (leaf-most) nodes only
      relevant_progress = relevant_ids.map { |id| progress_values[id] || 0.0 }
      overall = relevant_progress.any? ? relevant_progress.sum / relevant_progress.size : 0.0

      # Build progress_map: for each allowed_id, calculate average of its relevant descendants
      relationships = CreativeHierarchy
        .where(ancestor_id: allowed_ids, descendant_id: relevant_ids)
        .pluck(:ancestor_id, :descendant_id)

      aggregation = Hash.new { |h, k| h[k] = [] }
      relationships.each do |anc_id, desc_id|
        val = progress_values[desc_id]
        aggregation[anc_id] << val if val
      end

      progress_map = {}
      aggregation.each do |anc_id, values|
        progress_map[anc_id.to_s] = values.sum / values.size
      end

      # Also include nodes that are in relevant_ids themselves
      relevant_ids.each do |id|
        progress_map[id.to_s] ||= progress_values[id] || 0.0
      end

      [ progress_map, overall ]
    end

    # Rules match filters like any creative but never count toward progress.
    def progress_counted_ids(ids)
      excluded = Creative.where(id: ids.to_a).includes(:origin).reject(&:counts_toward_progress?).map(&:id)
      ids.to_a - excluded
    end

    def empty_result
      Result.new(
        matched_ids: Set.new,
        allowed_ids: Set.new,
        progress_map: {},
        overall_progress: 0.0
      )
    end
  end
end
end
