# frozen_string_literal: true

require "test_helper"

module Collavre
  class KeepEnqueueRecoveryTest < ActiveSupport::TestCase
    setup do
      @creative = creatives(:tshirt)
      @agent = users(:ai_bot)
      @topic = @creative.main_topic
      @turn = @creative.comments.create!(content: "work", user: users(:one), topic: @topic, skip_dispatch: true)
      seed_loop!(@creative, TriggerLoopConfig.build(
        @topic.id, source: "keep", start_comment_id: @turn.id, current_comment_id: @turn.id, cooldown_seconds: 0
      ))
      @task = Task.create!(name: "Keep turn", status: "running", creative: @creative, topic_id: @topic.id,
                          agent: @agent, trigger_event_name: "comment_created",
                          trigger_event_payload: @turn.reload.dispatch_payload.deep_stringify_keys)
      @creative.comments.create!(content: "finished [STATUS: DONE]", user: @agent, topic: @topic, task: @task, skip_dispatch: true)
    end

    test "enqueue failure revalidates durable identity despite an old creative snapshot" do
      @task.creative = Creative.find(@creative.id)
      LoopState.update!(@creative, topic: @topic) { |config| config["control_version"] = 9 }
      TriggerLoopCheckJob.stub(:perform_later, false) { @task.done! }
      config = loop_config(@creative, topic: @topic)
      assert_equal "awaiting_user", config["state"]
      assert_equal 10, config["control_version"]
      assert_equal 0, config["current_iteration"]
    end

    [ 0, 10 ].each do |cooldown|
      [ false, :raise ].each do |outcome|
        test "keep check enqueue #{outcome} with cooldown #{cooldown} releases committed turn" do
          LoopState.update!(@creative, topic: @topic) { |config| config["cooldown_seconds"] = cooldown }
          before = loop_config(@creative, topic: @topic).deep_dup
          enqueue = ->(*) { outcome == :raise ? raise(ActiveJob::EnqueueError, "queue unavailable") : false }
          queue = cooldown.positive? ? TriggerLoopCheckJob.set(wait: cooldown.seconds) : TriggerLoopCheckJob
          TriggerLoopCheckJob.stub(:set, queue) do
            queue.stub(:perform_later, enqueue) { @task.done! }
          end
          assert @task.reload.done?
          config = loop_config(@creative, topic: @topic)
          assert_equal "awaiting_user", config["state"]
          assert_equal before["current_iteration"], config["current_iteration"]
          assert_equal @turn.id, config["current_comment_id"]
          assert_equal before.fetch("control_version", 0) + 1, config["control_version"]
        end
      end
    end

    [ 0, 10 ].each do |cooldown|
      test "acknowledged check enqueue with cooldown #{cooldown} keeps ownership" do
        LoopState.update!(@creative, topic: @topic) { |config| config["cooldown_seconds"] = cooldown }
        before = loop_config(@creative, topic: @topic).deep_dup
        adapter = ActiveJob::QueueAdapters::TestAdapter.new
        TriggerLoopCheckJob.stub(:queue_adapter, adapter) do
          @task.done!
          assert_equal [ [ @task.id ] ], adapter.enqueued_jobs.map { |job| job[:args] }
          assert_equal before, loop_config(@creative, topic: @topic)
        end
      end
    end

    [ false, :raise ].each do |outcome|
      test "all sibling check publications #{outcome} release the keep turn" do
        sibling = @task.dup
        sibling.save!
        @creative.comments.create!(content: "finished", user: @agent, topic: @topic, task: sibling, skip_dispatch: true)
        enqueue = ->(*) { outcome == :raise ? raise(ActiveJob::EnqueueError, "queue unavailable") : false }
        TriggerLoopCheckJob.stub(:perform_later, enqueue) do
          @task.done!
          assert_equal "running", loop_config(@creative, topic: @topic)["state"]
          sibling.done!
        end
        config = loop_config(@creative, topic: @topic)
        assert_equal "awaiting_user", config["state"]
        assert_equal 1, config["control_version"]
        assert_equal 0, config["current_iteration"]
      end
    end

    test "acknowledged terminal sibling retains the turn after another enqueue fails" do
      sibling = @task.dup
      sibling.save!
      @creative.comments.create!(content: "finished", user: @agent, topic: @topic, task: sibling, skip_dispatch: true)
      TriggerLoopCheckJob.stub(:perform_later, Object.new) { @task.done! }
      TriggerLoopCheckJob.stub(:perform_later, false) { sibling.done! }
      assert_equal "running", loop_config(@creative, topic: @topic)["state"]
    end

    test "successful retry clears failed publication ownership marker" do
      sibling = @task.dup
      sibling.save!
      @creative.comments.create!(content: "finished", user: @agent, topic: @topic, task: sibling, skip_dispatch: true)
      TriggerLoopCheckJob.stub(:perform_later, false) { @task.done! }
      assert @task.reload.trigger_event_payload["keep_check_enqueue_failed"]
      TriggerLoopCheckJob.stub(:perform_later, Object.new) { @task.send(:check_trigger_loop_completion) }
      assert_equal false, @task.reload.trigger_event_payload["keep_check_enqueue_failed"]
      TriggerLoopCheckJob.stub(:perform_later, false) { sibling.done! }
      assert_equal "running", loop_config(@creative, topic: @topic)["state"]
    end

    test "drop check enqueue exception still propagates without changing state" do
      LoopState.update!(@creative, topic: @topic) { |config| config.delete("source") }
      before = loop_config(@creative, topic: @topic).deep_dup
      TriggerLoopCheckJob.stub(:perform_later, ->(*) { raise ActiveJob::EnqueueError }) do
        assert_raises(ActiveJob::EnqueueError) { @task.send(:check_trigger_loop_completion) }
      end
      assert_equal before, loop_config(@creative, topic: @topic)
    end

    [ "paused", "replacement", "next_turn" ].each do |change|
      test "check enqueue failure preserves concurrent #{change}" do
        enqueue = lambda do |*|
          config = loop_config(@creative, topic: @topic).deep_dup
          case change
          when "paused" then config["state"] = "paused"
          when "replacement"
            config["start_comment_id"] = @turn.id + 1
            config["generation"] += 1
          when "next_turn" then config["current_comment_id"] = @turn.id + 1
          end
          if change == "replacement"
            seed_loop!(@creative, config, topic: @topic)
          else
            LoopState.replace!(@creative, config, topic: @topic)
          end
          false
        end
        TriggerLoopCheckJob.stub(:perform_later, enqueue) { @task.done! }
        config = loop_config(@creative, topic: @topic)
        assert_equal change == "paused" ? "paused" : "running", config["state"]
        assert_equal @turn.id + 1, config["start_comment_id"] if change == "replacement"
        assert_equal @turn.id + 1, config["current_comment_id"] if change == "next_turn"
      end
    end
  end
end
