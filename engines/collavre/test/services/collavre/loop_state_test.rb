# frozen_string_literal: true

require "test_helper"

module Collavre
  class LoopStateTest < ActiveSupport::TestCase
    setup do
      @creative = creatives(:tshirt)
      @topic = @creative.main_topic
      @creative.update!(data: { "kind" => "project" })
    end

    def with_loop(**options)
      config = TriggerLoopConfig.build(@topic.id, **options)
      @creative.update!(data: { "kind" => "project", "trigger" => { "loop" => config } })
      config
    end

    def stored
      @creative.reload.data.dig("trigger", "loop")
    end

    test "readers return nil without a creative, data or loop" do
      assert_nil LoopState.read(nil)
      assert_nil LoopState.from_data(nil)
      assert_nil LoopState.read(@creative)
      assert_nil LoopState.snapshot(@creative)
      assert_nil LoopState.state(@creative)
      refute LoopState.running?(@creative)
      refute LoopState.active?(@creative)
      refute LoopState.keep?(@creative)
      assert_nil LoopState.current_comment_id(@creative)
      assert_nil LoopState.agent_id(@creative)
      assert_nil LoopState.goal(@creative)
      assert_nil LoopState.sidecar(nil, LoopState::QUEUED_DISPATCHES)
    end

    test "readers expose the stored config" do
      config = with_loop(source: "keep", current_comment_id: 7, agent_id: 3, goal: "Ship")
      assert_equal config, LoopState.read(@creative, topic: @topic)
      assert_equal config, LoopState.fetch(@creative.id)
      assert_equal config, LoopState.from_data(@creative.data)
      snapshot = LoopState.snapshot(@creative)
      assert_equal config, snapshot
      refute_same LoopState.read(@creative), snapshot
      assert_equal "running", LoopState.state(@creative)
      assert LoopState.running?(@creative)
      assert LoopState.active?(@creative)
      assert LoopState.keep?(@creative)
      assert_equal 7, LoopState.current_comment_id(@creative)
      assert_equal 3, LoopState.agent_id(@creative)
      assert_equal "Ship", LoopState.goal(@creative)
    end

    test "active covers running and pending verification only" do
      %w[running pending_verification].each do |state|
        with_loop(state: state)
        assert LoopState.active?(@creative), state
      end
      %w[paused awaiting_user completed max_reached stuck idle].each do |state|
        with_loop(state: state)
        refute LoopState.active?(@creative), state
        refute LoopState.running?(@creative), state
      end
    end

    test "fetch reads committed state rather than the in-memory record" do
      with_loop(state: "paused")
      stale = Creative.find(@creative.id)
      Creative.where(id: @creative.id).update_all(data: { "trigger" => { "loop" => { "state" => "running" } } })
      assert_equal "paused", LoopState.state(stale)
      assert_equal "running", LoopState.fetch(stale.id)["state"]
      assert_nil LoopState.fetch(-1)
    end

    test "keep turn generation identifies only the current keep turn" do
      assert_nil LoopState.keep_turn_generation(nil, 1)
      assert_nil LoopState.keep_turn_generation({ "source" => nil, "current_comment_id" => 1 }, 1)
      assert_nil LoopState.keep_turn_generation({ "source" => "keep", "current_comment_id" => 2 }, 1)
      assert_equal 0, LoopState.keep_turn_generation({ "source" => "keep", "current_comment_id" => 1 }, 1)
      assert_equal 4, LoopState.keep_turn_generation({ "source" => "keep", "current_comment_id" => 1, "generation" => 4 }, 1)
    end

    test "progress helpers default like the loop config" do
      assert_equal 0, LoopState.iteration(nil)
      assert_equal 10, LoopState.max_iterations(nil)
      assert_equal 10, LoopState.cooldown_seconds(nil)
      config = { "current_iteration" => 2, "max_iterations" => 5, "cooldown_seconds" => "0" }
      assert_equal 2, LoopState.iteration(config)
      assert_equal 5, LoopState.max_iterations(config)
      assert_equal 0, LoopState.cooldown_seconds(config)
    end

    test "bound to topic matches the loop's trigger topic" do
      refute LoopState.bound_to_topic?(@topic)
      with_loop
      assert LoopState.bound_to_topic?(@topic)
      other = @creative.topics.create!(name: "Other", user: @creative.user)
      refute LoopState.bound_to_topic?(other)
    end

    test "keep creatives selects keep loops in any state" do
      with_loop(source: "keep", state: "completed")
      assert_includes LoopState.keep_creatives, @creative
      with_loop
      refute_includes LoopState.keep_creatives, @creative
    end

    test "with lock locks the creative row and returns the block value" do
      assert_equal :done, LoopState.with_lock(@creative, topic: @topic) { :done }
    end

    test "build accepts a topic, a topic id or nil" do
      assert_equal @topic.id, LoopState.build(@topic)["trigger_topic_id"]
      assert_equal @topic.id, LoopState.build(@topic.id)["trigger_topic_id"]
      assert_nil LoopState.build(nil)["trigger_topic_id"]
      assert_equal "keep", LoopState.build(@topic, source: "keep")["source"]
      assert_equal 1, LoopState.build(@topic, source: "keep")["generation"]
    end

    test "start keep allocates the next generation and preserves other data" do
      @creative.update!(data: { "kind" => "project", "trigger" => {
        "keep_generation" => 4, LoopState::QUEUED_DISPATCHES => { "x" => 1 }, LoopState::RECOVERY => { "y" => 1 }
      } })
      config = LoopState.start_keep!(@creative, topic: @topic, start_comment_id: 9, current_comment_id: 9, "goal" => "Ship")
      assert_equal config, stored
      assert_equal 5, config["generation"]
      assert_equal "keep", config["source"]
      assert_equal "Ship", config["goal"]
      assert_equal 9, config["current_comment_id"]
      trigger = @creative.data["trigger"]
      assert_equal 5, trigger["keep_generation"]
      refute trigger.key?(LoopState::QUEUED_DISPATCHES)
      refute trigger.key?(LoopState::RECOVERY)
      assert_equal "project", @creative.data["kind"]
    end

    test "start keep works without existing data" do
      @creative.data = nil
      config = LoopState.start_keep!(@creative, topic: @topic.id)
      assert_equal 1, config["generation"]
      assert_equal @topic.id, stored["trigger_topic_id"]
    end

    test "next generation exceeds both the counter and the live loop generation" do
      data = { "trigger" => { "keep_generation" => 2, "loop" => { "generation" => 6 } } }
      assert_equal 7, LoopState.next_generation!(data)
      assert_equal 7, data.dig("trigger", "keep_generation")
      assert_equal 1, LoopState.next_generation!({})
    end

    test "drop trigger starts a loop when none exists" do
      @creative.data = nil
      assert_equal :started, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_equal "running", stored["state"]
      assert_nil stored["source"]
    end

    test "drop trigger treats an empty loop entry as absent" do
      @creative.update!(data: { "trigger" => { "loop" => {} } })
      assert_equal :started, LoopState.start_drop_trigger!(@creative, topic: nil)
      assert_equal "running", stored["state"]
    end

    test "drop trigger keeps an initialized drop loop" do
      config = with_loop(state: "paused")
      assert_equal :kept, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_equal config, stored
    end

    test "drop trigger preserves an active keep loop" do
      %w[running pending_verification].each do |state|
        config = with_loop(source: "keep", state: state)
        assert_equal :preserved_keep, LoopState.start_drop_trigger!(@creative, topic: @topic)
        assert_equal config, stored
      end
    end

    test "drop trigger replaces an inactive keep loop" do
      with_loop(source: "keep", state: "completed", goal: "Old")
      assert_equal :replaced_keep, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_nil stored["goal"]
      assert_nil stored["source"]
      assert_equal "running", stored["state"]
    end

    test "update yields config and data then persists both" do
      with_loop
      result = LoopState.update!(@creative, topic: @topic) do |config, data|
        config["state"] = "paused"
        data["kind"] = "changed"
      end
      assert_equal "paused", result["state"]
      assert_equal "paused", stored["state"]
      assert_equal "changed", @creative.data["kind"]
    end

    test "update without a loop is a no-op unless asked to create" do
      called = false
      assert_nil LoopState.update!(@creative) { called = true }
      refute called
      assert_nil stored

      result = LoopState.update!(@creative, create: true) { |config| config["state"] = "running" }
      assert_equal({ "state" => "running" }, result)
      assert_equal({ "state" => "running" }, stored)
    end

    test "update with create works without existing data" do
      @creative.data = nil
      LoopState.update!(@creative, create: true) { |config| config["state"] = "idle" }
      assert_equal "idle", stored["state"]
    end

    test "replace swaps the whole config" do
      with_loop(goal: "Old")
      LoopState.replace!(@creative, { "state" => "paused" }, topic: @topic)
      assert_equal({ "state" => "paused" }, stored)
    end

    test "await user bumps the control version unless told not to" do
      with_loop
      LoopState.await_user!(@creative, topic: @topic)
      assert_equal "awaiting_user", stored["state"]
      assert_equal 1, stored["control_version"]

      LoopState.update!(@creative) { |config| config["state"] = "running" }
      LoopState.await_user!(@creative, bump_control: false)
      assert_equal "awaiting_user", stored["state"]
      assert_equal 1, stored["control_version"]
    end

    test "await user without a loop does nothing" do
      assert_nil LoopState.await_user!(@creative)
      assert_nil stored
    end

    test "clear removes only the loop" do
      with_loop
      @creative.update!(data: @creative.data.deep_merge("trigger" => { "keep_generation" => 3 }))
      LoopState.clear!(@creative, topic: @topic)
      assert_nil stored
      assert_equal 3, @creative.data.dig("trigger", "keep_generation")
      assert_equal "project", @creative.data["kind"]
    end

    test "clear tolerates missing data" do
      @creative.data = nil
      LoopState.clear!(@creative)
      assert_equal({}, @creative.reload.data)
    end

    test "write sidecar sets and removes entries beside the loop" do
      config = with_loop
      LoopState.write_sidecar!(@creative, LoopState::QUEUED_DISPATCHES, { "comment_id" => 1 })
      assert_equal({ "comment_id" => 1 }, LoopState.sidecar(@creative.reload, LoopState::QUEUED_DISPATCHES))
      assert_equal config, stored
      LoopState.write_sidecar!(@creative, LoopState::QUEUED_DISPATCHES, nil)
      assert_nil LoopState.sidecar(@creative.reload, LoopState::QUEUED_DISPATCHES)
      assert_equal config, stored
    end

    test "write sidecar works without existing data" do
      @creative.data = nil
      LoopState.write_sidecar!(@creative, LoopState::RECOVERY, { "since" => "now" })
      assert_equal({ "since" => "now" }, LoopState.sidecar(@creative.reload, LoopState::RECOVERY))
    end

    test "stage writers change memory only until the caller saves" do
      @creative.update!(data: { "kind" => "project" })
      LoopState.stage_sidecar(@creative, LoopState::RECOVERY, nil)
      refute @creative.changed?
      LoopState.stage_sidecar(@creative, LoopState::RECOVERY, { "since" => "now" })
      LoopState.stage(@creative, { "state" => "awaiting_user" }, topic: @topic)
      assert_nil LoopState.fetch(@creative.id)
      assert_equal "awaiting_user", LoopState.state(@creative)
      @creative.save!
      assert_equal "awaiting_user", stored["state"]
      LoopState.stage_sidecar(@creative, LoopState::RECOVERY, nil)
      @creative.save!
      assert_nil LoopState.sidecar(@creative.reload, LoopState::RECOVERY)
    end

    test "stage creates the trigger entry when missing" do
      @creative.update!(data: { "kind" => "project" })
      LoopState.stage(@creative, { "state" => "idle" })
      assert_equal "idle", LoopState.state(@creative)
    end

    test "bump control version starts from zero" do
      config = {}
      LoopState.bump_control_version(config)
      LoopState.bump_control_version(config)
      assert_equal 2, config["control_version"]
    end
  end
end
