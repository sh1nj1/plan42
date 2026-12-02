# frozen_string_literal: true

# Workflow rules no longer count toward their parent's progress. Persisted
# rollups still include active ones, so recompute every parent of an active
# rule placement (the rule or a linked shell of it); saving a parent cascades
# to its ancestors. Archived placements were never counted and are left alone.
class RecomputeProgressWithoutRules < ActiveRecord::Migration[8.1]
  def up
    creatives = Collavre::Creative
    rule_ids = creatives.where("data->>'kind' = ?", "workflow_rule").pluck(:id)
    return if rule_ids.empty?

    parent_ids = creatives.where(id: rule_ids).or(creatives.where(origin_id: rule_ids))
                          .active.where.not(parent_id: nil).distinct.pluck(:parent_id)
    creatives.where(id: parent_ids).find_each do |parent|
      Collavre::Creatives::ProgressService.new(parent).update_progress_from_children!
    end
  end

  def down
    # Rollups are derived data; the previous averages are not restored.
  end
end
