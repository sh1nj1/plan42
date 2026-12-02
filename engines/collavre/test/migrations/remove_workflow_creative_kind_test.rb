# frozen_string_literal: true

require "test_helper"
require Rails.root.join("engines/collavre/db/migrate/20261203000002_remove_workflow_creative_kind")

class RemoveWorkflowCreativeKindTest < ActiveSupport::TestCase
  setup do
    @owner = users(:one)
  end

  test "turns workflow creatives into plain documents and keeps rules and context connections" do
    workflow = create(description: "Workflow", data: {
      "kind" => "workflow", "workflow" => { "mode" => "shadow" }, "context_ids" => [ 5 ], "content_type" => "markdown"
    })
    rule = create(description: "Rule", parent: workflow, sequence: 3,
                  data: { "kind" => "workflow_rule", "workflow_rule" => { "on" => "comment_created" } })
    target = create(description: "Target", data: { "context_ids" => [ workflow.id, rule.id ],
                                                   "disabled_context_ids" => [ rule.id ] })
    project = create(description: "Project", data: { "kind" => "project", "workflow" => { "mode" => "on" } })
    target_data = target.reload.data
    updated_at = workflow.reload.updated_at

    RemoveWorkflowCreativeKind.new.up

    assert_equal({ "context_ids" => [ 5 ], "content_type" => "markdown" }, workflow.reload.data)
    assert_equal updated_at, workflow.updated_at
    assert_equal [ workflow.id, 3, "workflow_rule" ], [ rule.reload.parent_id, rule.sequence, rule.data["kind"] ]
    assert_equal target_data, target.reload.data
    assert_equal({ "kind" => "project", "workflow" => { "mode" => "on" } }, project.reload.data)
    assert_empty Collavre::Creative.where("data->>'kind' = ?", "workflow")
  end

  test "rollback leaves plain documents alone" do
    plain = create(description: "Former workflow", data: { "context_ids" => [ 1 ] })

    RemoveWorkflowCreativeKind.new.down

    assert_equal({ "context_ids" => [ 1 ] }, plain.reload.data)
  end

  private

  def create(**attributes)
    Collavre::Creative.create!({ user: @owner, progress: 0.0 }.merge(attributes))
  end
end
