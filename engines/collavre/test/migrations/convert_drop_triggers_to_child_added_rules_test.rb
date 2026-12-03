# frozen_string_literal: true

require "test_helper"
require Rails.root.join("engines/collavre/db/migrate/20261203000008_convert_drop_triggers_to_child_added_rules")

class ConvertDropTriggersToChildAddedRulesTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @owner = users(:one)
    @agent = users(:ai_bot)
  end

  test "turns an enabled container into a linked child_added rule and drops the flag" do
    container = create(description: "Review stage", user: users(:two), data: {
      "trigger" => { "on_child_enter" => true, "keep" => 1 }, "context_ids" => [ 5 ], "content_type" => "markdown"
    })
    create(description: "Done task", parent: container, progress: 1.0)
    progress = container.reload.progress

    migrate

    rule = Collavre::Creative.find_by!(parent_id: container.id, id: container.reload.context_ids.last)
    assert_equal({ "trigger" => { "keep" => 1 }, "context_ids" => [ 5, rule.id ], "content_type" => "markdown" }, container.data)
    assert rule.workflow_rule?
    assert_equal users(:two).id, rule.user_id
    assert_equal ConvertDropTriggersToChildAddedRules::INSTRUCTION, rule.description
    assert_equal ConvertDropTriggersToChildAddedRules::RULE, rule.data["workflow_rule"]
    assert_equal progress, container.reload.progress

    parsed = Collavre::Workflow::Rule.from(rule)
    assert_equal [ "child_added", "agent", [], { "scope" => "direct" } ],
      [ parsed.event_name, parsed.handler_type, parsed.agent_ids, parsed.conditions ]
  end

  test "removes disabled flags, empty trigger data and flags of creatives that cannot hold rules" do
    disabled = create(description: "Off", data: { "trigger" => { "on_child_enter" => false } })
    inbox = create(description: "Inbox", data: { "kind" => "inbox", "trigger" => { "on_child_enter" => true } })
    parent = create(description: "Rules")
    rule = create(description: "Rule", parent: parent, data: {
      "kind" => "workflow_rule", "workflow_rule" => { "on" => "comment_created" }, "trigger" => { "on_child_enter" => true }
    })
    untouched = create(description: "Loop only", data: { "trigger" => { "other" => true } })

    assert_no_difference -> { Collavre::Creative.count } do
      migrate
    end

    assert_equal({}, disabled.reload.data)
    assert_equal({ "kind" => "inbox" }, inbox.reload.data)
    assert_equal({ "kind" => "workflow_rule", "workflow_rule" => { "on" => "comment_created" } }, rule.reload.data)
    assert_equal({ "trigger" => { "other" => true } }, untouched.reload.data)
  end

  test "is idempotent and reuses a rule created by an interrupted run" do
    container = create(description: "Stage", data: { "trigger" => { "on_child_enter" => true } })
    migrate
    rule_id = container.reload.context_ids.sole

    Collavre::Creative.where(id: container.id).update_all(data: { "trigger" => { "on_child_enter" => true } })
    assert_no_difference -> { Collavre::Creative.count } do
      2.times { migrate }
    end

    assert_equal({ "context_ids" => [ rule_id ] }, container.reload.data)
  end

  test "a child added to a converted container runs the rule like Drop Trigger did" do
    container = create(description: "Review stage", data: { "trigger" => { "on_child_enter" => true } })
    perform_enqueued_jobs(only: Collavre::PermissionCacheJob) do
      Collavre::CreativeShare.create!(creative: container, user: @agent, shared_by: @owner, permission: :write)
    end
    migrate
    # Creating the child enqueues ChildAddedJob, which the inline test adapter
    # runs once, as the queue does in production.
    child = create(description: "Incoming", parent: container)

    execution = Collavre::Workflow::Execution.where(rule_id: container.reload.context_ids.last).sole
    assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
    message = Collavre::Comment.find(execution.context.dig("invocation", "comment", "id"))
    assert_equal [ "Drop Trigger", child.id ], [ message.topic.name, message.creative_id ]
    assert_includes message.content, ConvertDropTriggersToChildAddedRules::INSTRUCTION
    config = Collavre::LoopState.read(child, topic: message.topic)
    assert_equal [ "rule", "running", 10, 10 ],
      config.values_at("source", "state", "max_iterations", "cooldown_seconds")
  end

  test "rollback leaves converted data alone" do
    container = create(description: "Stage", data: { "context_ids" => [ 1 ] })

    ConvertDropTriggersToChildAddedRules.new.down

    assert_equal({ "context_ids" => [ 1 ] }, container.reload.data)
  end

  private

  def migrate
    ConvertDropTriggersToChildAddedRules.new.up
  end

  def create(**attributes)
    perform_enqueued_jobs(only: Collavre::PermissionCacheJob) do
      Collavre::Creative.create!({ user: @owner, progress: 0.0 }.merge(attributes))
    end
  end
end
