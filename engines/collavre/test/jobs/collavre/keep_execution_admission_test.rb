# frozen_string_literal: true

require "test_helper"

module Collavre
  class KeepExecutionAdmissionTest < ActiveSupport::TestCase
    setup do
      @creative = creatives(:tshirt)
      @agent = users(:ai_bot)
      @agent.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
      CreativeShare.find_or_create_by!(creative: @creative, user: @agent).update!(permission: "feedback")
      CreativeSharesCache.find_or_create_by!(creative: @creative, user: @agent, permission: :feedback)
      @topic = @creative.main_topic
      @turn = @creative.comments.create!(content: "Keep turn", user: users(:one), topic: @topic, skip_dispatch: true)
      @config = TriggerLoopConfig.build(@topic.id, source: "keep", start_comment_id: @turn.id, current_comment_id: @turn.id)
      @creative.update!(data: { "trigger" => { "loop" => @config } })
      @context = @turn.reload.dispatch_payload.deep_stringify_keys
      Orchestration::ResourceTracker.for(@agent).reset!
    end

    test "execution time permission rejection releases the current keep turn" do
      Creatives::PermissionChecker.stub(:current_allowed?, false) { dispatch }
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
      assert_equal 0, Task.where(creative: @creative, topic_id: @topic.id).count
    end

    test "assignment rejection releases the current keep turn" do
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { dispatch }
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "queued dispatch cannot create a task after replacement" do
      replacement = @config.merge("start_comment_id" => @turn.id + 1, "current_comment_id" => @turn.id + 1)
      @creative.update!(data: { "trigger" => { "loop" => replacement } })
      assert_no_difference "Task.count" do
        AiAgentService.stub(:new, ->(*) { flunk "Superseded job executed" }) { dispatch }
      end
      assert_equal replacement, @creative.reload.data.dig("trigger", "loop")
    end

    test "queued dispatch cannot create a task after pause" do
      @creative.update!(data: { "trigger" => { "loop" => @config.merge("state" => "paused") } })
      assert_no_difference "Task.count" do
        AiAgentService.stub(:new, ->(*) { flunk "Paused job executed" }) { dispatch }
      end
      assert_equal "paused", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "restored job rejected at execution releases its pending restoration" do
      anchor = @creative.comments.create!(content: "Covering", user: users(:one), topic: @topic, skip_dispatch: true)
      covering = Task.create!(name: "Cover", status: "running", creative: @creative, agent: @agent,
        topic_id: @topic.id, trigger_event_name: "comment_created", trigger_event_payload: anchor.dispatch_payload.deep_stringify_keys)
      assert Orchestration::DeliveryRecord.claim_drop!(covering, @turn.id)
      restored = nil
      AiAgentJob.stub(:perform_later, ->(*args) { restored = args; true }) do
        Orchestration::Matcher.stub(:permits_creative_access?, true) { covering.update!(status: "failed") }
      end
      assert restored
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { AiAgentJob.new.perform(*restored) }
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "offline selected agent releases a current dispatch without a task" do
      User.stub(:find, @agent) do
        @agent.stub(:claude_channel_agent?, true) do
          @agent.stub(:claude_channel_online?, false) { dispatch }
        end
      end
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "rejected dispatch preserves another active owner" do
      owner = task_for("running")
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { dispatch }
      assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
      assert_equal "running", owner.reload.status
    end

    test "rejected dispatch preserves another pending restoration" do
      owner = task_for("running")
      assert Orchestration::DeliveryRecord.claim_drop!(owner, @turn.id)
      owner.update_columns(status: "failed")
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { dispatch }
      assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "unchanged current dispatch executes after admission locks are released" do
      service = Object.new
      @transactions_before = Task.connection.open_transactions
      service.define_singleton_method(:call) { true }
      factory = ->(*) { assert_equal @transactions_before, Task.connection.open_transactions; service }
      AiAgentService.stub(:new, factory) { assert_difference("Task.count", 1) { dispatch } }
    end

    test "resumed waiter is cancelled after its keep generation is replaced" do
      waiter = task_for("pending")
      replacement = @config.merge("start_comment_id" => @turn.id + 1, "current_comment_id" => @turn.id + 1)
      @creative.update!(data: { "trigger" => { "loop" => replacement } })
      AiAgentService.stub(:new, ->(*) { flunk "Stale waiter executed" }) { AiAgentJob.new.perform(waiter) }
      assert_equal "cancelled", waiter.reload.status
      assert_equal replacement, @creative.reload.data.dig("trigger", "loop")
    end

    test "resumed waiter losing permission releases the current turn" do
      waiter = task_for("pending")
      Creatives::PermissionChecker.stub(:current_allowed?, false) { AiAgentJob.new.perform(waiter) }
      assert_equal "cancelled", waiter.reload.status
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "current admitted waiter can finish normally" do
      waiter = task_for("pending")
      service = Object.new
      service.define_singleton_method(:call) { true }
      AiAgentService.stub(:new, ->(*) { service }) { AiAgentJob.new.perform(waiter) }
      assert_equal "done", waiter.reload.status
    end

    test "restored dispatch does not start after a replacement is installed" do
      owner = task_for("running")
      assert Orchestration::DeliveryRecord.claim_drop!(owner, @turn.id)
      restored = nil
      AiAgentJob.stub(:perform_later, ->(*args) { restored = args; true }) { owner.update!(status: "failed") }
      assert restored
      replacement = @config.merge("start_comment_id" => @turn.id + 1, "current_comment_id" => @turn.id + 1)
      @creative.update!(data: { "trigger" => { "loop" => replacement } })
      assert_no_difference "Task.count" do
        AiAgentService.stub(:new, ->(*) { flunk "Superseded restoration executed" }) { AiAgentJob.new.perform(*restored) }
      end
      assert_equal replacement, @creative.reload.data.dig("trigger", "loop")
    end

    test "ordinary dispatch rejection still returns its rejected acknowledgement" do
      @context["comment"].delete("keep_loop_generation")
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { assert_equal :rejected, dispatch }
      assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "revoked creative access is rechecked without trusting the enqueue snapshot" do
      CreativeShare.find_by!(creative: @creative, user: @agent).update!(permission: "no_access")
      CreativeSharesCache.where(creative: @creative, user: @agent).update_all(permission: :feedback)
      assert @creative.reload.has_permission?(@agent, :feedback)
      AiAgentService.stub(:new, ->(*) { flunk "Revoked dispatch executed" }) do
        assert_no_difference("Task.count") { assert_equal :rejected, dispatch }
      end
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "read-only current access rejects a waiter despite stale feedback cache" do
      waiter = task_for("pending")
      CreativeShare.find_by!(creative: @creative, user: @agent).update!(permission: "read")
      CreativeSharesCache.where(creative: @creative, user: @agent).update_all(permission: :feedback)
      assert @creative.reload.has_permission?(@agent, :feedback)
      AiAgentService.stub(:new, ->(*) { flunk "Revoked waiter executed" }) { AiAgentJob.new.perform(waiter) }
      assert_equal "cancelled", waiter.reload.status
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "same-anchor replay rebuilding retains stale keep identity" do
      @context["comment"]["keep_restore_task_id"] = 123
      replacement = @config.merge("start_comment_id" => @turn.id + 1, "current_comment_id" => @turn.id + 1)
      @creative.update!(data: { "trigger" => { "loop" => replacement } })
      @context = Orchestration::TaskCoalescer.reanchor_payload(@context, @turn.reload)
      assert_equal 123, @context.dig("comment", "keep_restore_task_id")
      assert_equal @config["generation"], @context.dig("comment", "keep_loop_generation")
      assert_no_difference("Task.count") { assert_equal :rejected, dispatch }
      assert_equal replacement, @creative.reload.data.dig("trigger", "loop")
    end

    test "acquiring a different anchor does not inherit the old keep identity" do
      @context["comment"]["keep_restore_task_id"] = 123
      other = @creative.comments.create!(content: "Unrelated", user: users(:one), topic: @topic, skip_dispatch: true)
      moved = Orchestration::TaskCoalescer.reanchor_payload(@context, other)
      refute moved.dig("comment", "keep_loop_generation")
      refute moved.dig("comment", "keep_restore_task_id")
    end

    test "rejected dispatch preserves an acknowledged queued sibling" do
      sibling = users(:channel_bot)
      Orchestration::KeepQueuedDispatches.reserve!(@context, @agent)
      Orchestration::KeepQueuedDispatches.reserve!(@context, sibling)
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { dispatch }
      assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
      assert_equal [ sibling.id ], @creative.data.dig("trigger", "keep_queued_dispatches", "agent_ids")
      Orchestration::KeepQueuedDispatches.release!(@context, users(:one))
      assert_equal [ sibling.id ], @creative.reload.data.dig("trigger", "keep_queued_dispatches", "agent_ids")
    end

    [ false, :raise, :acknowledged ].each do |outcome|
      test "queued rejection respects terminal check publication #{outcome}" do
        owner = task_for("running")
        @creative.comments.create!(content: "finished", user: @agent, topic: @topic, task: owner, skip_dispatch: true)
        @creative.update!(data: @creative.data.deep_merge("trigger" => { "loop" => { "cooldown_seconds" => 0 } }))
        Orchestration::KeepQueuedDispatches.reserve!(@context, @agent)
        enqueue = ->(*) { outcome == :raise ? raise(ActiveJob::EnqueueError, "queue unavailable") : outcome }
        TriggerLoopCheckJob.stub(:perform_later, enqueue) { owner.done! }
        assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
        assert_equal outcome != :acknowledged, owner.reload.trigger_event_payload["keep_check_enqueue_failed"]
        assert_no_difference("Task.count") do
          Creatives::PermissionChecker.stub(:current_allowed?, false) { assert_equal :rejected, dispatch }
        end
        config = @creative.reload.data.dig("trigger", "loop")
        assert_equal outcome == :acknowledged ? "running" : "awaiting_user", config["state"]
        assert_equal outcome == :acknowledged ? 0 : 1, config.fetch("control_version", 0)
        assert_equal 0, config["current_iteration"]
        assert_nil @creative.data.dig("trigger", "keep_queued_dispatches")
      end
    end

    test "last queued dispatch rejection releases the turn and its reservation" do
      Orchestration::KeepQueuedDispatches.reserve!(@context, @agent)
      Orchestration::Matcher.stub(:prepare_waiting_payload, nil) { dispatch }
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
      assert_nil @creative.data.dig("trigger", "keep_queued_dispatches")
    end

    test "admitted dispatch clears its reservation and a new turn replaces stale ones" do
      Orchestration::KeepQueuedDispatches.reserve!(@context, @agent)
      service = Object.new
      service.define_singleton_method(:call) { true }
      AiAgentService.stub(:new, ->(*) { service }) { dispatch }
      assert_nil @creative.reload.data.dig("trigger", "keep_queued_dispatches")
      Orchestration::KeepQueuedDispatches.reserve!(@context, @agent)
      next_context = @context.deep_merge("comment" => { "id" => @turn.id + 1 })
      @creative.update!(data: @creative.reload.data.deep_merge("trigger" => { "loop" => { "current_comment_id" => @turn.id + 1 } }))
      Orchestration::KeepQueuedDispatches.reserve!(next_context, @agent)
      assert_equal({ "comment_id" => @turn.id + 1, "agent_ids" => [ @agent.id ] },
        @creative.reload.data.dig("trigger", "keep_queued_dispatches").slice("comment_id", "agent_ids"))
      Orchestration::KeepQueuedDispatches.release!(@context, @agent)
      assert Orchestration::KeepQueuedDispatches.pending?(@creative.reload, @turn.id + 1)
    end

    test "ordinary and restored contexts are not reserved" do
      ordinary = @context.deep_dup.tap { |context| context["comment"].delete("keep_loop_generation") }
      restored = @context.deep_merge("comment" => { "keep_restore_task_id" => 1 })
      [ ordinary, restored, nil ].each { |context| Orchestration::KeepQueuedDispatches.reserve!(context, @agent) }
      assert_nil @creative.reload.data.dig("trigger", "keep_queued_dispatches")
    end

    test "enqueue reserves accepted keep jobs and releases failed ones" do
      enqueuer = Object.new.extend(Orchestration::JobEnqueue)
      enqueuer.instance_variable_set(:@event_name, "comment_created")
      job = Struct.new(:successfully_enqueued?).new(true)
      AiAgentJob.stub(:perform_later, job) do
        enqueuer.send(:enqueue_agent_job, @agent, @context, { timing: :immediate }, require_enqueue_ack: true)
      end
      assert Orchestration::KeepQueuedDispatches.pending?(@creative.reload, @turn.id)
      AiAgentJob.stub(:perform_later, false) do
        assert_raises(ActiveJob::EnqueueError) do
          enqueuer.send(:enqueue_agent_job, users(:channel_bot), @context, { timing: :immediate }, require_enqueue_ack: true)
        end
      end
      assert_equal [ @agent.id ], @creative.reload.data.dig("trigger", "keep_queued_dispatches", "agent_ids")
    end

    test "response-less completion preserves a queued sibling dispatch" do
      Orchestration::KeepQueuedDispatches.reserve!(@context, users(:channel_bot))
      owner = task_for("running")
      owner.update!(status: "failed")
      assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
    end

    test "all siblings own the turn before the first published job can reject" do
      sibling = users(:channel_bot)
      enqueuer = batch_enqueuer
      published = []
      publish = lambda do |agent_id, _event, context|
        published << agent_id
        Orchestration::Matcher.stub(:prepare_waiting_payload, nil) do
          Orchestration::KeepDispatchAdmission.call(context, User.find(agent_id)) { :rejected }
        end
        if published.one?
          assert_equal "running", @creative.reload.data.dig("trigger", "loop", "state")
          assert_equal [ sibling.id ], @creative.data.dig("trigger", "keep_queued_dispatches", "agent_ids")
        end
        Struct.new(:successfully_enqueued?).new(true)
      end
      AiAgentJob.stub(:perform_later, publish) do
        enqueuer.send(:enqueue_jobs, [ @agent, sibling ].map { |agent| { agent: agent, timing: :immediate } },
          context_for: nil, require_enqueue_ack: true)
      end
      assert_equal [ @agent.id, sibling.id ], published
      assert_equal "awaiting_user", @creative.reload.data.dig("trigger", "loop", "state")
      assert_nil @creative.data.dig("trigger", "keep_queued_dispatches")
    end

    test "failed publication releases every unpublished sibling reservation" do
      [ false, :raise ].each do |failure|
        enqueuer = batch_enqueuer
        publish = ->(*) { failure == :raise ? raise(ActiveJob::EnqueueError) : false }
        AiAgentJob.stub(:perform_later, publish) do
          assert_raises(ActiveJob::EnqueueError) do
            enqueuer.send(:enqueue_jobs, [ @agent, users(:channel_bot) ].map { |agent| { agent: agent, timing: :immediate } },
              context_for: nil, require_enqueue_ack: true)
          end
        end
        assert_nil @creative.reload.data.dig("trigger", "keep_queued_dispatches")
      end
    end

    test "notice failure retains published ownership and releases unpublished siblings" do
      enqueuer = batch_enqueuer
      enqueuer.define_singleton_method(:post_waiting_notice) { |*| raise "notice failed" }
      queue = Object.new
      queue.define_singleton_method(:perform_later) { |*| Struct.new(:successfully_enqueued?).new(true) }
      AiAgentJob.stub(:set, queue) do
        assert_raises(RuntimeError) do
          enqueuer.send(:enqueue_jobs, [ @agent, users(:channel_bot) ].map { |agent| { agent: agent, timing: :delayed, delay: 1 } },
            context_for: nil, require_enqueue_ack: true)
        end
      end
      assert_equal [ @agent.id ], @creative.reload.data.dig("trigger", "keep_queued_dispatches", "agent_ids")
    end

    def batch_enqueuer
      enqueuer = Object.new.extend(Orchestration::JobEnqueue)
      enqueuer.instance_variable_set(:@event_name, "comment_created")
      context = @context
      enqueuer.define_singleton_method(:context_for_agent) { |*| context }
      enqueuer.define_singleton_method(:log_decision) { |*| }
      enqueuer.define_singleton_method(:already_handled?) { |*| false }
      enqueuer
    end

    def task_for(status)
      Task.create!(name: "Keep owner", status: status, creative: @creative, agent: @agent,
        topic_id: @topic.id, trigger_event_name: "comment_created", trigger_event_payload: @context.deep_dup)
    end

    private

    def dispatch
      AiAgentJob.new.perform(@agent.id, "comment_created", @context)
    end
  end
end
