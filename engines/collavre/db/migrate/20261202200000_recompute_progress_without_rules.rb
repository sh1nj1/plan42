# frozen_string_literal: true

# Workflow rules no longer count toward their parent's progress. Persisted
# rollups still include active ones, so recompute every parent of an active
# rule placement (the rule or any linked shell chained to it); saving a parent cascades
# to its ancestors. Archived placements were never counted and are left alone.
class RecomputeProgressWithoutRules < ActiveRecord::Migration[8.1]
  def up
    creatives = Collavre::Creative
    placement_ids = rule_placement_ids(creatives.where("data->>'kind' = ?", "workflow_rule").pluck(:id))
    parent_ids = creatives.where(id: placement_ids).active.where.not(parent_id: nil).distinct.pluck(:parent_id)
    creatives.where(id: parent_ids).find_each do |parent|
      Collavre::Creatives::ProgressService.new(parent).update_progress_from_children!
    end
  end

  def down
    # Rollups are derived data; the previous averages are not restored.
  end

  private

  # Rules plus every linked shell reaching one, however long the link chain.
  def rule_placement_ids(rule_ids)
    ids = rule_ids.to_set
    frontier = rule_ids
    while frontier.any?
      frontier = Collavre::Creative.where(origin_id: frontier).where.not(id: ids.to_a).pluck(:id)
      ids.merge(frontier)
    end
    ids.to_a
  end
end
