# frozen_string_literal: true

require "test_helper"

module Collavre
  class LoopStateTest < ActiveSupport::TestCase
    setup do
      @creative = creatives(:tshirt)
      @topic = @creative.main_topic
      @creative.update!(data: { "kind" => "project" })
    end

    def with_loop(topic: @topic, **options)
      seed_loop!(@creative, TriggerLoopConfig.build(LoopState.topic_id(topic), **options), topic: topic)
    end

    def stored(topic = @topic)
      LoopState.read(@creative, topic: topic)
    end

    def other_topic(name = "Other")
      @creative.topics.create!(name: name, user: @creative.user)
    end

    test "readers return nil without a creative, topic or loop" do
      with_loop(topic: other_topic)
      assert_nil LoopState.read(nil, topic: @topic)
      assert_nil LoopState.read(@creative, topic: nil)
      assert_nil LoopState.fetch(nil, topic: @topic)
      assert_nil LoopState.read(@creative, topic: @topic)
      assert_nil LoopState.snapshot(@creative, topic: @topic)
      assert_nil LoopState.state(@creative, topic: @topic)
      refute LoopState.running?(@creative, topic: @topic)
      refute LoopState.active?(@creative, topic: @topic)
      refute LoopState.keep?(@creative, topic: @topic)
      assert_nil LoopState.current_comment_id(@creative, topic: @topic)
      assert_nil LoopState.agent_id(@creative, topic: @topic)
      assert_nil LoopState.goal(@creative, topic: @topic)
      assert_nil LoopState.updated_at(@creative, topic: @topic)
      assert_nil LoopState.updated_at(nil, topic: @topic)
      assert_nil LoopState.sidecar(nil, LoopState::QUEUED_DISPATCHES, topic: @topic)
      assert_nil LoopState.sidecar(@creative, LoopState::QUEUED_DISPATCHES, topic: @topic)
    end

    test "readers expose the topic's stored config" do
      config = with_loop(source: "keep", current_comment_id: 7, agent_id: 3, goal: "Ship")
      assert_equal config, LoopState.read(@creative, topic: @topic)
      assert_equal config, LoopState.read(@creative, topic: @topic.id)
      assert_equal config, LoopState.fetch(@creative.id, topic: @topic)
      snapshot = LoopState.snapshot(@creative, topic: @topic)
      assert_equal config, snapshot
      refute_same LoopState.read(@creative, topic: @topic), snapshot
      assert_equal "running", LoopState.state(@creative, topic: @topic)
      assert LoopState.running?(@creative, topic: @topic)
      assert LoopState.active?(@creative, topic: @topic)
      assert LoopState.keep?(@creative, topic: @topic)
      assert_equal 7, LoopState.current_comment_id(@creative, topic: @topic)
      assert_equal 3, LoopState.agent_id(@creative, topic: @topic)
      assert_equal "Ship", LoopState.goal(@creative, topic: @topic)
      assert_equal live_loop_run(@creative).updated_at, LoopState.updated_at(@creative, topic: @topic)
    end

    test "a loop belongs to its creative" do
      with_loop
      assert_nil LoopState.read(creatives(:root_parent), topic: @topic)
    end

    test "active covers running and pending verification only" do
      %w[running pending_verification].each do |state|
        with_loop(state: state)
        assert LoopState.active?(@creative, topic: @topic), state
      end
      %w[paused awaiting_user completed max_reached stuck idle].each do |state|
        with_loop(state: state)
        refute LoopState.active?(@creative, topic: @topic), state
        refute LoopState.running?(@creative, topic: @topic), state
      end
    end

    test "reads see committed state" do
      with_loop(state: "paused")
      LoopRun.live.where(topic_id: @topic.id).update_all(config: { "state" => "running" })
      assert_equal "running", LoopState.fetch(@creative.id, topic: @topic)["state"]
      assert_nil LoopState.fetch(-1, topic: @topic)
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

    test "bound to topic matches topics with a live loop" do
      refute LoopState.bound_to_topic?(@topic)
      with_loop
      assert LoopState.bound_to_topic?(@topic)
      refute LoopState.bound_to_topic?(other_topic)
      LoopState.clear!(@creative, topic: @topic)
      refute LoopState.bound_to_topic?(@topic)
    end

    test "each keep loop yields live keep and rule loops in any state" do
      with_loop(source: "keep", state: "completed")
      other = other_topic
      with_loop(topic: other)
      rule_topic = other_topic("Rule")
      with_loop(topic: rule_topic, source: "rule")
      archived = other_topic("Archived")
      with_loop(topic: archived, source: "keep")
      LoopState.clear!(@creative, topic: archived)

      yielded = []
      LoopState.each_keep_loop { |creative, topic_id| yielded << [ creative, topic_id ] }
      assert_equal [ [ @creative, @topic.id ], [ @creative, rule_topic.id ] ], yielded
    end

    test "primary prefers an active loop, then the most recent one" do
      assert_nil LoopState.primary(nil)
      assert_nil LoopState.primary(Creative.new)
      assert_nil LoopState.primary(@creative)
      assert_nil LoopState.primary_topic_id(@creative)

      with_loop(state: "running")
      other = other_topic
      paused = with_loop(topic: other, state: "paused")
      assert_equal @topic.id, LoopState.primary_topic_id(@creative)

      LoopState.update!(@creative, topic: @topic) { |config| config["state"] = "completed" }
      travel 1.minute do
        LoopState.update!(@creative, topic: other) { |config| config["goal"] = "touched" }
      end
      assert_equal paused.merge("goal" => "touched"), LoopState.primary(@creative)
      assert_equal other.id, LoopState.primary_topic_id(@creative)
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

    test "start keep supersedes the topic's loop under the next generation" do
      with_loop(source: "keep", generation: 4)
      LoopState.write_sidecar!(@creative, LoopState::QUEUED_DISPATCHES, { "x" => 1 }, topic: @topic)
      previous = live_loop_run(@creative)

      config = LoopState.start_keep!(@creative, topic: @topic, start_comment_id: 9, current_comment_id: 9, "goal" => "Ship")
      assert_equal config, stored
      assert_equal 5, config["generation"]
      assert_equal "keep", config["source"]
      assert_equal "Ship", config["goal"]
      assert_equal 9, config["current_comment_id"]
      assert_equal @topic.id, config["trigger_topic_id"]
      assert previous.reload.archived_at
      assert_nil LoopState.sidecar(@creative, LoopState::QUEUED_DISPATCHES, topic: @topic)
      assert_equal({ "kind" => "project" }, @creative.reload.data)
    end

    test "keep generations never repeat within a topic" do
      LoopState.start_keep!(@creative, topic: @topic)
      LoopState.clear!(@creative, topic: @topic)
      assert_equal 2, LoopState.start_keep!(@creative, topic: @topic.id)["generation"]
      assert_equal 1, LoopState.start_keep!(@creative, topic: other_topic)["generation"]
    end

    test "starting a loop needs a topic" do
      assert_raises(ArgumentError) { LoopState.start_keep!(@creative, topic: nil) }
      assert_raises(ArgumentError) { LoopState.start_drop_trigger!(@creative, topic: nil) }
      assert_raises(ArgumentError) { LoopState.update!(@creative, topic: nil, create: true) { nil } }
    end

    test "next generation exceeds the topic's generations and drops the run's sidecars" do
      with_loop(source: "keep", generation: 6)
      LoopState.write_sidecar!(@creative, LoopState::QUEUED_DISPATCHES, { "x" => 1 }, topic: @topic)
      LoopState.write_sidecar!(@creative, LoopState::RECOVERY, { "y" => 1 }, topic: @topic)
      LoopState.update!(@creative, topic: @topic) do |config, run|
        assert_equal 7, LoopState.next_generation!(run)
        config["generation"] = 7
      end
      assert_nil LoopState.sidecar(@creative, LoopState::QUEUED_DISPATCHES, topic: @topic)
      assert_nil LoopState.sidecar(@creative, LoopState::RECOVERY, topic: @topic)

      run = LoopRun.new(topic: other_topic, creative: @creative, config: { "generation" => 2 })
      assert_equal 3, LoopState.next_generation!(run)
    end

    test "drop trigger starts a loop when the topic has none" do
      assert_equal :started, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_equal "running", stored["state"]
      assert_nil stored["source"]
      assert_equal "drop_trigger", live_loop_run(@creative).source
    end

    test "drop trigger treats an empty loop config as absent" do
      seed_loop!(@creative, {}, topic: @topic)
      assert_equal :started, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_equal "running", stored["state"]
    end

    test "drop trigger keeps an initialized drop loop" do
      config = with_loop(state: "paused")
      assert_equal :kept, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_equal config, stored
    end

    test "drop trigger preserves an active keep loop in the same topic" do
      %w[running pending_verification].each do |state|
        config = with_loop(source: "keep", state: state)
        assert_equal :preserved_keep, LoopState.start_drop_trigger!(@creative, topic: @topic)
        assert_equal config, stored
      end
    end

    test "drop trigger replaces an inactive keep loop in the same topic" do
      with_loop(source: "keep", state: "completed", goal: "Old")
      assert_equal :replaced_keep, LoopState.start_drop_trigger!(@creative, topic: @topic)
      assert_nil stored["goal"]
      assert_nil stored["source"]
      assert_equal "running", stored["state"]
    end

    test "drop trigger and keep in different topics of one creative run independently" do
      keep = with_loop(source: "keep", state: "running", goal: "Keep going")
      drop_topic = other_topic("Drop Trigger")
      assert_equal :started, LoopState.start_drop_trigger!(@creative, topic: drop_topic)
      assert_equal keep, stored
      assert_equal "running", stored(drop_topic)["state"]
      assert_nil stored(drop_topic)["source"]

      LoopState.await_user!(@creative, topic: drop_topic)
      assert_equal "running", stored["state"]
      LoopState.clear!(@creative, topic: @topic)
      assert_equal "awaiting_user", stored(drop_topic)["state"]
    end

    test "rule loop starts as a rule run and leaves an active loop in the topic alone" do
      config = LoopState.start_rule!(@creative, topic: @topic, rule_id: 7, agent_id: 9, max_iterations: 3)
      assert_equal "rule", config["source"]
      assert LoopState.rule?(@creative, topic: @topic)
      refute LoopState.keep?(@creative, topic: @topic)
      run = live_loop_run(@creative, topic: @topic)
      assert_equal [ "rule", 9, 3 ], [ run.source, run.agent_id, run.max ]

      assert_nil LoopState.start_rule!(@creative, topic: @topic, rule_id: 8)
      assert_equal run, live_loop_run(@creative, topic: @topic)

      with_loop(source: "keep", state: "completed")
      assert_equal "rule", LoopState.start_rule!(@creative, topic: @topic, rule_id: 8)["source"]
      assert_equal 1, LoopRun.live.where(topic_id: @topic.id).count
      assert_raises(ArgumentError) { LoopState.start_rule!(@creative, topic: nil) }
    end

    test "two topics of one creative loop concurrently" do
      second = other_topic
      first_keep = LoopState.start_keep!(@creative, topic: @topic, current_comment_id: 1)
      second_keep = LoopState.start_keep!(@creative, topic: second, current_comment_id: 2)
      assert LoopState.running?(@creative, topic: @topic)
      assert LoopState.running?(@creative, topic: second)

      threads = [ [ @topic, "first" ], [ second, "second" ] ].map do |topic, goal|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            creative = Creative.find(@creative.id)
            LoopState.with_lock(creative, topic: topic) do
              LoopState.update!(creative, topic: topic) { |config| config["goal"] = goal }
            end
          end
        end
      end
      threads.each(&:join)

      assert_equal first_keep.merge("goal" => "first"), stored
      assert_equal second_keep.merge("goal" => "second"), stored(second)
      assert_equal 2, LoopRun.live.where(creative_id: @creative.id).count
    end

    test "a topic has at most one live loop" do
      with_loop
      assert_raises(ActiveRecord::RecordNotUnique) do
        LoopRun.create!(topic: @topic, creative: @creative, config: LoopState.build(@topic))
      end
    end

    test "update yields config and run then persists the config" do
      with_loop
      result = LoopState.update!(@creative, topic: @topic) do |config, run|
        assert_kind_of LoopRun, run
        config["state"] = "paused"
      end
      assert_equal "paused", result["state"]
      assert_equal "paused", stored["state"]
      assert_equal "paused", live_loop_run(@creative).state
    end

    test "update without a loop is a no-op unless asked to create" do
      called = false
      assert_nil LoopState.update!(@creative, topic: @topic) { called = true }
      refute called
      assert_nil stored

      result = LoopState.update!(@creative, topic: @topic, create: true) { |config| config["state"] = "running" }
      assert_equal({ "state" => "running" }, result)
      assert_equal({ "state" => "running" }, stored)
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

      LoopState.update!(@creative, topic: @topic) { |config| config["state"] = "running" }
      LoopState.await_user!(@creative, topic: @topic, bump_control: false)
      assert_equal "awaiting_user", stored["state"]
      assert_equal 1, stored["control_version"]
    end

    test "await user without a loop does nothing" do
      assert_nil LoopState.await_user!(@creative, topic: @topic)
      assert_nil stored
    end

    test "clear archives only the topic's loop" do
      with_loop
      other = other_topic
      kept = with_loop(topic: other)
      run = live_loop_run(@creative, topic: @topic)
      LoopState.clear!(@creative, topic: @topic)
      assert_nil stored
      assert run.reload.archived_at
      assert_equal kept, stored(other)
      assert_nil LoopState.clear!(@creative, topic: @topic)
    end

    test "write sidecar sets and removes entries beside the loop" do
      config = with_loop
      LoopState.write_sidecar!(@creative, LoopState::QUEUED_DISPATCHES, { "comment_id" => 1 }, topic: @topic)
      assert_equal({ "comment_id" => 1 }, LoopState.sidecar(@creative, LoopState::QUEUED_DISPATCHES, topic: @topic))
      assert_equal config, stored
      LoopState.write_sidecar!(@creative, LoopState::RECOVERY, { "since" => "now" }, topic: @topic)
      assert_equal({ "since" => "now" }, LoopState.sidecar(@creative, LoopState::RECOVERY, topic: @topic))
      LoopState.write_sidecar!(@creative, LoopState::QUEUED_DISPATCHES, nil, topic: @topic)
      assert_nil LoopState.sidecar(@creative, LoopState::QUEUED_DISPATCHES, topic: @topic)
      assert_equal config, stored
    end

    test "write sidecar without a loop does nothing" do
      assert_nil LoopState.write_sidecar!(@creative, LoopState::RECOVERY, { "since" => "now" }, topic: @topic)
      with_loop
      assert_raises(KeyError) { LoopState.sidecar(@creative, "unknown", topic: @topic) }
    end

    test "destroying the topic ends its loop" do
      other = other_topic
      with_loop(topic: other, source: "keep")
      kept = with_loop
      other.destroy!
      assert_equal 0, LoopRun.where(topic_id: other.id).count
      assert_equal kept, stored
    end

    test "bump control version starts from zero" do
      config = {}
      LoopState.bump_control_version(config)
      LoopState.bump_control_version(config)
      assert_equal 2, config["control_version"]
    end
  end
end
