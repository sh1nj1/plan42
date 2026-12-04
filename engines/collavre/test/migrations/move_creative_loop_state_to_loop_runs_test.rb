# frozen_string_literal: true

require "test_helper"
require Rails.root.join("engines/collavre/db/migrate/20261203000001_move_creative_loop_state_to_loop_runs")

class MoveCreativeLoopStateToLoopRunsTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @creative = Collavre::Creative.create!(user: @user, description: "Looping")
    @main = @creative.main_topic
  end

  def legacy!(creative, trigger)
    Collavre::Creative.where(id: creative.id).update_all(data: { "kind" => "project", "trigger" => trigger })
  end

  def migrate
    migration = MoveCreativeLoopStateToLoopRuns.new
    migration.verbose = false
    migration.up
  end

  def runs(creative = @creative)
    Collavre::LoopRun.where(creative_id: creative.id).order(:id)
  end

  test "moves the loop and its sidecars into a run for the recorded topic and strips them" do
    keep = @creative.topics.create!(name: "Keep", user: @user)
    config = Collavre::TriggerLoopConfig.build(keep.id, source: "keep", generation: 3, current_comment_id: 11,
                                               agent_id: users(:ai_bot).id, goal: "Ship", current_iteration: 2,
                                               max_iterations: 5, cooldown_seconds: 0)
    legacy!(@creative, "on_child_enter" => true, "loop" => config, "keep_generation" => 3,
            "keep_queued_dispatches" => { "comment_id" => 11 }, "keep_loop_recovery" => { "since" => "now" })

    migrate

    run = runs.sole
    assert_equal keep.id, run.topic_id
    assert_equal config, run.config
    assert_equal [ "keep", "running", 2, 5, 0, 3, 11, "Ship", users(:ai_bot).id ],
                 [ run.source, run.state, run.iteration, run.max, run.cooldown, run.generation,
                   run.current_comment_id, run.goal, run.agent_id ]
    assert_equal({ "comment_id" => 11 }, run.queued_dispatches)
    assert_equal({ "since" => "now" }, run.recovery)
    assert_nil run.archived_at
    assert_equal({ "kind" => "project", "trigger" => { "on_child_enter" => true } }, @creative.reload.data)
    assert_equal config, Collavre::LoopState.read(@creative, topic: keep)
  end

  test "is idempotent and drops an emptied trigger entry" do
    legacy!(@creative, "loop" => { "state" => "paused", "trigger_topic_id" => @main.id }, "keep_generation" => 1)
    migrate
    migrate

    assert_equal 1, runs.count
    assert_equal "drop_trigger", runs.sole.source
    assert_equal({ "kind" => "project" }, @creative.reload.data)
  end

  test "a loop without a recorded topic runs where the loop code resolved it" do
    drop_topic = @creative.topics.create!(name: "Drop Trigger", user: @user)
    legacy!(@creative, "loop" => { "state" => "running" })
    migrate
    assert_equal drop_topic.id, runs.sole.topic_id
    assert_equal drop_topic.id, runs.sole.config["trigger_topic_id"]

    keep_creative = Collavre::Creative.create!(user: @user, description: "Keep")
    keep_main = keep_creative.main_topic
    keep_creative.topics.create!(name: "Drop Trigger", user: @user)
    legacy!(keep_creative, "loop" => { "source" => "keep", "state" => "awaiting_user" })
    migrate
    assert_equal keep_main.id, runs(keep_creative).sole.topic_id

    drop_creative = Collavre::Creative.create!(user: @user, description: "Drop without its topic")
    drop_main = drop_creative.main_topic
    legacy!(drop_creative, "loop" => { "state" => "running", "source" => "unknown" })
    migrate
    assert_equal [ drop_main.id, "drop_trigger" ], [ runs(drop_creative).sole.topic_id, runs(drop_creative).sole.source ]
  end

  test "an unreachable loop is dropped" do
    other = Collavre::Creative.create!(user: @user, description: "Other").main_topic
    legacy!(@creative, "loop" => { "state" => "running", "trigger_topic_id" => other.id })
    bare = Collavre::Creative.create!(user: @user, description: "No topics")
    bare.topics.destroy_all
    legacy!(bare, "loop" => { "state" => "running" }, "keep_loop_recovery" => { "since" => "now" })
    deleted = Collavre::Creative.create!(user: @user, description: "Deleted topic")
    legacy!(deleted, "loop" => { "state" => "running", "trigger_topic_id" => -1 })

    migrate

    assert_empty Collavre::LoopRun.where(creative_id: [ @creative.id, bare.id, deleted.id ])
    [ @creative, bare, deleted ].each { |creative| assert_equal({ "kind" => "project" }, creative.reload.data) }
  end

  test "a topic that already has a live run keeps it" do
    live = seed_loop!(@creative, Collavre::TriggerLoopConfig.build(@main.id, source: "keep"))
    legacy!(@creative, "loop" => { "state" => "paused", "trigger_topic_id" => @main.id })

    migrate

    assert_equal live, Collavre::LoopState.read(@creative, topic: @main)
    assert runs.last.archived_at
    assert_equal "paused", runs.last.state
  end

  test "ignores creatives without loop state and non-hash entries" do
    Collavre::Creative.where(id: @creative.id).update_all(data: { "trigger" => { "on_child_enter" => true } })
    other = Collavre::Creative.create!(user: @user, description: "Odd")
    Collavre::Creative.where(id: other.id).update_all(data: { "trigger" => { "loop" => "broken" } })

    migrate

    assert_equal({ "trigger" => { "on_child_enter" => true } }, @creative.reload.data)
    assert_equal({}, other.reload.data)
    assert_empty Collavre::LoopRun.where(creative_id: [ @creative.id, other.id ])
  end

  test "down is a no-op" do
    seed_loop!(@creative, { "state" => "running" })
    migration = MoveCreativeLoopStateToLoopRuns.new
    migration.verbose = false
    assert_nil migration.down
    assert_equal 1, runs.count
  end
end
