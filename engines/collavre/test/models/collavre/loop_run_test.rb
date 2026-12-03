# frozen_string_literal: true

require "test_helper"

module Collavre
  class LoopRunTest < ActiveSupport::TestCase
    include ActionCable::TestHelper

    setup do
      @creative = creatives(:tshirt)
      @topic = @creative.main_topic
    end

    test "mirrors the config into typed columns" do
      config = TriggerLoopConfig.build(@topic.id, source: "keep", state: "paused", current_iteration: 2,
                                       max_iterations: 5, cooldown_seconds: 0, generation: 3,
                                       current_comment_id: 9, goal: "Ship", agent_id: 7, rule_id: 8)
      run = LoopRun.create!(topic: @topic, creative: @creative, config: config)

      assert_equal config, run.reload.config
      assert_equal [ "keep", "paused", 2, 5, 0, 3, 9, "Ship", 7, 8 ],
                   [ run.source, run.state, run.iteration, run.max, run.cooldown, run.generation,
                     run.current_comment_id, run.goal, run.agent_id, run.rule_id ]
      assert_equal @topic, run.topic
      assert_equal @creative, run.creative
    end

    test "defaults like the loop config" do
      run = LoopRun.create!(topic: @topic, creative: @creative, config: nil)
      assert_equal({}, run.config)
      assert_equal [ "drop_trigger", "running", 0, 10, 10, nil ],
                   [ run.source, run.state, run.iteration, run.max, run.cooldown, run.generation ]

      run.update!(config: { "source" => "rule", "state" => "completed" })
      assert_equal [ "rule", "completed" ], [ run.source, run.state ]
      run.update!(config: { "source" => "legacy" })
      assert_equal "drop_trigger", run.source
    end

    test "a topic holds at most one live run" do
      LoopRun.create!(topic: @topic, creative: @creative, config: {})
      assert_raises(ActiveRecord::RecordNotUnique) { LoopRun.create!(topic: @topic, creative: @creative, config: {}) }

      LoopRun.live.find_by!(topic: @topic).archive!
      assert LoopRun.create!(topic: @topic, creative: @creative, config: {})
    end

    test "every committed loop change sends the topic's current loop to the topic sidebar" do
      stream = TopicsChannel.broadcasting_for(@creative)

      run = nil
      broadcasts = capture_broadcasts(stream) do
        run = LoopRun.create!(topic: @topic, creative: @creative, config: { "source" => "rule", "state" => "running" })
      end
      assert_equal [ { "action" => "updated", "topic" => { "id" => @topic.id, "loop" => { "state" => "running", "source" => "rule" } } } ],
                   broadcasts

      # Superseding archives the old run and creates the new one in one
      # transaction; both callbacks report the run that is live afterwards.
      broadcasts = capture_broadcasts(stream) do
        LoopRun.transaction do
          run.archive!
          LoopRun.create!(topic: @topic, creative: @creative, config: { "source" => "keep", "state" => "paused" })
        end
      end
      assert_equal [ { "state" => "paused", "source" => "keep" } ] * 2, broadcasts.map { |b| b.dig("topic", "loop") }

      broadcasts = capture_broadcasts(stream) { LoopRun.live.find_by!(topic: @topic).archive! }
      assert_equal [ nil ], broadcasts.map { |b| b.dig("topic", "loop") }
    end

    test "a loop whose topic is gone broadcasts nothing to the sidebar" do
      run = LoopRun.create!(topic: @topic, creative: @creative, config: {})
      run.topic_id = 0
      assert_no_broadcasts(TopicsChannel.broadcasting_for(@creative)) { run.send(:broadcast_topic_loop) }
    end

    test "every committed loop change broadcasts the creative update" do
      previous_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      run = nil
      assert_enqueued_with(job: CreativeBroadcastJob, args: ->(args) { args[0] == @creative.id && args[1] == "updated" }) do
        run = LoopRun.create!(topic: @topic, creative: @creative, config: { "state" => "running" })
      end
      assert_enqueued_jobs 1, only: CreativeBroadcastJob do
        run.update!(config: { "state" => "completed" })
      end
      assert_enqueued_jobs 1, only: CreativeBroadcastJob do
        run.archive!
      end
    ensure
      ActiveJob::Base.queue_adapter = previous_adapter
    end

    test "archive retires the run" do
      run = LoopRun.create!(topic: @topic, creative: @creative, config: {})
      assert_includes LoopRun.live, run
      run.archive!
      assert run.archived_at
      assert_not_includes LoopRun.live, run
      assert_includes @creative.loop_runs, run
      assert_includes @topic.loop_runs, run
    end
  end
end
