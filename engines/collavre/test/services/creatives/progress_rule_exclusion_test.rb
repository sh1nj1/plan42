# frozen_string_literal: true

require "test_helper"

module Creatives
  class ProgressRuleExclusionTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @parent = create(description: "Parent")
      @done = create(description: "Done", progress: 1.0, parent: @parent)
    end

    test "rules never count toward the parent rollup" do
      create(description: "Rule", progress: 0.0, parent: @parent, data: rule_data)
      create(description: "Open", progress: 0.0, parent: @parent)
      assert_in_delta 0.5, @parent.reload.progress
    end

    test "adding, editing and destroying a rule leaves the parent untouched" do
      leaf = create(description: "Leaf", progress: 1.0, parent: @parent)
      rule = create(description: "Rule", progress: 0.0, parent: leaf, data: rule_data)
      assert_in_delta 1.0, leaf.reload.progress
      rule.update!(description: "Edited rule")
      rule.update!(data: rule_data.merge("workflow_rule" => { "on" => "comment_created" }))
      assert_in_delta 1.0, leaf.reload.progress
      rule.destroy!
      assert_in_delta 1.0, leaf.reload.progress
    end

    test "a child that becomes a rule leaves the rollup, and rejoins when it stops being one" do
      open = create(description: "Open", progress: 0.0, parent: @parent)
      assert_in_delta 0.5, @parent.reload.progress
      open.update!(data: rule_data)
      assert_in_delta 1.0, @parent.reload.progress
      open.update!(data: {})
      assert_in_delta 0.5, @parent.reload.progress
    end

    test "a sole child turning into a rule leaves no counted children" do
      leaf = create(description: "Leaf", progress: 0.0, parent: @parent)
      only = create(description: "Only", progress: 1.0, parent: leaf)
      assert_in_delta 1.0, leaf.reload.progress
      only.update!(data: rule_data)
      assert_in_delta 0.0, leaf.reload.progress
    end

    test "destroying a counted child still refreshes the parent" do
      open = create(description: "Open", progress: 0.0, parent: @parent)
      open.destroy!
      assert_in_delta 1.0, @parent.reload.progress
    end

    test "moving a rule away does not recompute its old parent" do
      leaf = create(description: "Leaf", progress: 1.0, parent: @parent)
      rule = create(description: "Rule", parent: leaf, data: rule_data)
      rule.update!(parent: @parent)
      assert_in_delta 1.0, leaf.reload.progress
      assert_in_delta 1.0, @parent.reload.progress
    end

    test "linked shells of a rule are excluded like their origin" do
      rule = create(description: "Rule", data: rule_data)
      create(description: "Open", progress: 0.0, parent: @parent)
      Creative.create!(user: @user, description: "Shell", origin: rule, parent: @parent)
      assert_in_delta 0.5, @parent.reload.progress
      assert_not Creative.find_by!(origin_id: rule.id).counts_toward_progress?
    end

    test "archiving a rule does not refresh its parent; archiving a counted child does" do
      leaf = create(description: "Leaf", progress: 1.0, parent: @parent)
      rule = create(description: "Rule", parent: leaf, data: rule_data)
      rule.archive!
      assert_in_delta 1.0, leaf.reload.progress

      open = create(description: "Open", progress: 0.0, parent: @parent)
      assert_in_delta 2.0 / 3, @parent.reload.progress
      open.archive!
      assert_in_delta 1.0, @parent.reload.progress
    end

    test "archiving a linked rule shell does not refresh the shell's parent" do
      leaf = create(description: "Leaf", progress: 1.0, parent: @parent)
      rule = create(description: "Rule", data: rule_data)
      shell = Creative.create!(user: @user, description: "Shell", origin: rule, parent: leaf)
      shell.archive_placement_subtree!
      assert_in_delta 1.0, leaf.reload.progress

      counted_origin = create(description: "Task", progress: 0.0)
      counted_shell = Creative.create!(user: @user, description: "Task shell", origin: counted_origin, parent: @parent)
      assert_in_delta 2.0 / 3, @parent.reload.progress
      counted_shell.archive_placement_subtree!
      assert_in_delta 1.0, @parent.reload.progress
    end

    test "counting_toward_progress scope filters registered non-counting kinds only" do
      rule = create(description: "Rule", parent: @parent, data: rule_data)
      custom = create(description: "Custom", parent: @parent, data: { "kind" => "project" })
      ids = Creative.where(parent: @parent).counting_toward_progress.pluck(:id)
      assert_includes ids, @done.id
      assert_includes ids, custom.id
      assert_not_includes ids, rule.id

      Collavre::CreativeTypes.stub(:all, []) do
        assert_includes Creative.where(parent: @parent).counting_toward_progress.pluck(:id), rule.id
      end
    end

    test "tag and plan progress skip rules" do
      rule = create(description: "Rule", progress: 0.0, parent: @parent, data: rule_data)
      assert_in_delta 1.0, @parent.reload.progress_for_plan(Set[@done.id, rule.id])

      workflow = create(description: "Workflow", progress: 0.25)
      only_rule = create(description: "Only rule", parent: workflow, data: rule_data)
      assert_in_delta 0.25, workflow.reload.progress_for_plan(Set[workflow.id, only_rule.id])

      label = Label.create!(creative: create(description: "Tagged"), owner: @user)
      Tag.create!(creative_id: @done.id, label: label)
      Tag.create!(creative_id: rule.id, label: label)
      assert_in_delta 1.0, @parent.progress_for_tags([ label.id ], @user)
    end

    test "filtered progress ignores matched rules" do
      rule = create(description: "Rule", progress: 0.0, parent: @parent, data: rule_data)
      scope = Creative.where(id: [ @done.id, rule.id ])
      result = FilterPipeline.new(user: @user, params: {}, scope: scope).call
      assert_includes result.allowed_ids, rule.id.to_s
      assert_in_delta 1.0, result.overall_progress
      assert_in_delta 1.0, result.progress_map[@parent.id.to_s]
      assert_nil result.progress_map[rule.id.to_s]
    end

    private

    def rule_data
      { "kind" => "workflow_rule" }
    end

    def create(description:, progress: 0.0, **attributes)
      Creative.create!({ user: @user, description:, progress: }.merge(attributes))
    end
  end
end
