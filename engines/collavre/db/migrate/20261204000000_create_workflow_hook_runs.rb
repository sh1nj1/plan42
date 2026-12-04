# frozen_string_literal: true

# One row per (rule, reply) a post_response hook has claimed. The unique index
# is the claim: a hook runs only after inserting its row, so concurrent or
# retried jobs never run the same rule for the same reply twice, with or
# without a task to record it on.
class CreateWorkflowHookRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :workflow_hook_runs do |t|
      # The rule creative id, not a foreign key: a run outlives its rule.
      t.bigint :rule_id, null: false
      t.references :comment, null: false, foreign_key: { on_delete: :cascade }
      t.string :status, null: false, default: "running"
      t.json :result
      t.timestamps
    end

    add_index :workflow_hook_runs, [ :rule_id, :comment_id ], unique: true, name: "workflow_hook_run_identity"
  end
end
