# frozen_string_literal: true

require "test_helper"
require_relative "../../db/migrate/20261202200000_recompute_progress_without_rules"

module Collavre
  class RecomputeProgressWithoutRulesTest < ActiveSupport::TestCase
    test "recomputes parents of rules and of linked rule shells" do
      owner = users(:one)
      workflow = Creative.create!(user: owner, description: "Workflow", progress: 0)
      Creative.create!(user: owner, description: "Done", progress: 1.0, parent: workflow)
      rule = Creative.create!(user: owner, description: "Rule", progress: 0, parent: workflow,
                              data: { "kind" => "workflow_rule" })
      holder = Creative.create!(user: owner, description: "Holder", progress: 0)
      Creative.create!(user: owner, description: "Done too", progress: 1.0, parent: holder)
      shell = Creative.create!(user: owner, origin: rule, parent: holder)
      downstream = Creative.create!(user: owner, description: "Downstream", progress: 0)
      Creative.create!(user: owner, description: "Done three", progress: 1.0, parent: downstream)
      Creative.create!(user: owner, origin: shell, parent: downstream)
      untouched = Creative.create!(user: owner, description: "Untouched", progress: 0.25)
      archived_parent = Creative.create!(user: owner, description: "Archived rule parent", progress: 0)
      Creative.create!(user: owner, description: "Archived rule", parent: archived_parent,
                       data: { "kind" => "workflow_rule" }, archived_at: Time.current)
      shell_parent = Creative.create!(user: owner, description: "Archived shell parent", progress: 0)
      Creative.create!(user: owner, origin: rule, parent: shell_parent, archived_at: Time.current)
      Creative.where(id: [ archived_parent.id, shell_parent.id ]).update_all(progress: 1.0)
      # Persisted rollups from before rules were excluded.
      Creative.where(id: [ workflow.id, holder.id, downstream.id ]).update_all(progress: 0.5)

      RecomputeProgressWithoutRules.new.up

      assert_in_delta 1.0, workflow.reload.progress
      assert_in_delta 1.0, holder.reload.progress
      assert_in_delta 1.0, downstream.reload.progress
      assert_in_delta 0.25, untouched.reload.progress
      assert_in_delta 1.0, archived_parent.reload.progress
      assert_in_delta 1.0, shell_parent.reload.progress
    end

    test "does nothing without rules and keeps rollups on rollback" do
      Creative.where("data->>'kind' = ?", "workflow_rule").delete_all
      assert_nothing_raised { RecomputeProgressWithoutRules.new.up }
      assert_nothing_raised { RecomputeProgressWithoutRules.new.down }
    end
  end
end
