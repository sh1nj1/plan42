# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class RedeliveredExecutionTest < ActiveJob::TestCase
      setup do
        @previous_queue_adapter = ActiveJob::Base.queue_adapter
        ActiveJob::Base.queue_adapter = :test
        @agent = users(:ai_bot)
        @job_id = SecureRandom.uuid
        @task = Task.create!(name: "Interrupted turn", agent: @agent, status: "running",
          trigger_event_payload: ExecutionFence.stamp({}, job_id: @job_id))
      end

      teardown { ActiveJob::Base.queue_adapter = @previous_queue_adapter }

      def redeliver
        job = AiAgentJob.new(@agent.id, "comment_created", { "comment" => { "id" => 1 } })
        job.job_id = @job_id
        job.perform_now
      end

      test "a redelivered job recovers the running attempt it left behind instead of skipping it" do
        assert_no_difference "Task.count" do
          assert_enqueued_with(job: AiAgentJob, args: [ @task ]) { redeliver }
        end

        @task.reload
        assert_equal "pending", @task.status
        assert_equal 1, @task.resume_count
        assert_equal "server_restart", @task.trigger_event_payload.dig("resume_context", "reason")
        assert RetiredTaskExecution.exists?(execution_job_id: @job_id)
      end

      test "a second redelivery of the retired job does nothing" do
        redeliver
        assert_no_enqueued_jobs(only: AiAgentJob) { redeliver }
        assert_equal 1, @task.reload.resume_count
      end

      test "a delegated attempt whose handoff never started is recovered" do
        @task.update!(status: "delegated",
          trigger_event_payload: ExecutionFence.pending_handoff(@task.trigger_event_payload))
        assert RedeliveredExecution.recover!(@job_id)
        assert_equal "pending", @task.reload.status
      end

      test "a delegated attempt that may have reached the agent is left alone" do
        payload = @task.trigger_event_payload.merge(
          ExecutionFence::HANDOFF_KEY => { "generation" => ExecutionFence.generation(@task), "state" => "started" }
        )
        @task.update!(status: "delegated", trigger_event_payload: payload)
        assert RedeliveredExecution.recover!(@job_id)
        assert_equal "delegated", @task.reload.status
        assert_not RetiredTaskExecution.exists?(execution_job_id: @job_id)
      end

      test "a redelivery after its turn settled does not answer again" do
        @task.update!(status: "done")
        assert_no_difference "Task.count" do
          assert_no_enqueued_jobs(only: AiAgentJob) { assert RedeliveredExecution.recover!(@job_id) }
        end
        assert_equal "done", @task.reload.status
      end

      test "a resume limit escalates the attempt and still retires the job" do
        @task.update!(resume_count: TaskResumer::MAX_RESUMES)
        assert_no_enqueued_jobs(only: AiAgentJob) { assert RedeliveredExecution.recover!(@job_id) }
        assert_equal "escalated", @task.reload.status
        assert RetiredTaskExecution.exists?(execution_job_id: @job_id)
      end

      test "first runs, queue-retry reclaims and failed attempts are not redeliveries" do
        assert_not RedeliveredExecution.recover!(SecureRandom.uuid)

        @task.update!(status: "pending")
        assert_not RedeliveredExecution.recover!(@job_id)

        @task.update!(status: "failed")
        assert_not RedeliveredExecution.recover!(@job_id)
      end
      test "recovery sets the earlier attempt aside so its late writes are fenced" do
        old_generation = ExecutionFence.generation(@task)
        @task.update!(resume_count: TaskResumer::MAX_RESUMES)
        assert RedeliveredExecution.recover!(@job_id)

        @task.reload
        assert_equal "escalated", @task.status
        assert ExecutionFence.superseded?(@task, old_generation)
        assert_equal @job_id, @task.trigger_event_payload[ExecutionFence::JOB_KEY]
      end

      test "an error surfacing on the recovered attempt does not fail the resumed turn" do
        old_generation = ExecutionFence.generation(@task)
        redeliver
        assert_equal "pending", @task.reload.status

        assert_nothing_raised do
          AiAgentJob.new.send(:fail_turn!, @task, old_generation, StandardError.new("late provider error"))
        end
        assert_equal "pending", @task.reload.status
      end

      test "an error while the turn is suspended under the same generation leaves it suspended" do
        generation = ExecutionFence.generation(@task)
        TaskResumer.suspend!(@task, reason: "server_restart")
        assert_equal "suspended", @task.reload.status

        assert_nothing_raised do
          AiAgentJob.new.send(:fail_turn!, @task, generation, StandardError.new("late provider error"))
        end
        assert_equal "suspended", @task.reload.status
      end

      test "the earlier worker's ensure does not release the slot of the attempt resumed under it" do
        old_generation = ExecutionFence.generation(@task)
        tracker = ResourceTracker.for(@agent)
        tracker.reset!
        # The earlier worker read its row, then stalled before settling.
        stale_row = Task.find(@task.id)

        redeliver
        # The resumed attempt reserves the same task-keyed slot.
        tracker.reserve!(@task.id)

        Task.stub(:find_by, stale_row) do
          AiAgentJob.new.send(:settle_attempt!, @task, old_generation, tracker)
        end
        assert_equal 1, tracker.active_jobs
      ensure
        tracker&.reset!
      end

      test "the current attempt's ensure still releases its slot" do
        tracker = ResourceTracker.for(@agent)
        tracker.reset!
        tracker.reserve!(@task.id)

        AiAgentJob.new.send(:settle_attempt!, @task, ExecutionFence.generation(@task), tracker)
        assert_equal 0, tracker.active_jobs
      ensure
        tracker&.reset!
      end

      test "an attempt whose task is gone still releases its slot" do
        tracker = ResourceTracker.for(@agent)
        tracker.reset!
        tracker.reserve!(@task.id)
        generation = ExecutionFence.generation(@task)
        @task.delete

        AiAgentJob.new.send(:settle_attempt!, @task, generation, tracker)
        assert_equal 0, tracker.active_jobs
      ensure
        tracker&.reset!
      end

      test "an error on the current attempt still fails the turn and re-raises" do
        error = StandardError.new("provider error")
        raised = assert_raises(StandardError) do
          AiAgentJob.new.send(:fail_turn!, @task, ExecutionFence.generation(@task), error)
        end
        assert_same error, raised
        assert_equal "failed", @task.reload.status
      end

      test "a redelivery that finds its turn stopped drains the topic Stop left to it" do
        creative = creatives(:tshirt)
        topic = Topic.create!(name: "Redelivery topic", creative: creative, user: users(:one))
        @task.update!(status: "cancelled", topic_id: topic.id, creative_id: creative.id,
          trigger_event_payload: @task.trigger_event_payload.merge("topic" => { "id" => topic.id }))

        drained, released = [], []
        tracker = Object.new
        tracker.define_singleton_method(:release!) { |id, **| released << id }
        ResourceTracker.stub(:for, tracker) do
          AgentOrchestrator.stub(:dequeue_next_for_topic, ->(*args) { drained << args }) do
            assert RedeliveredExecution.recover!(@job_id)
          end
        end

        assert_equal [ [ topic.id, creative.id ] ], drained
        assert_equal [ @task.id ], released
        assert_equal "cancelled", @task.reload.status
      end

      test "a redelivered task-form job whose turn was stopped still drains the topic" do
        # Stop left the drain to a live worker, then a deploy killed that worker
        # before its ensure ran. The released AiAgentJob(task) comes back and
        # must do the drain its cancelled-task branch used to do.
        creative = creatives(:tshirt)
        topic = Topic.create!(name: "Task-form redelivery", creative: creative, user: users(:one))
        @task.update!(status: "cancelled", topic_id: topic.id, creative_id: creative.id,
          trigger_event_payload: @task.trigger_event_payload.merge("topic" => { "id" => topic.id }))

        drained = []
        AgentOrchestrator.stub(:dequeue_next_for_topic, ->(*args) { drained << args }) do
          job = AiAgentJob.new(@task)
          job.job_id = @job_id
          job.perform_now
        end

        assert_equal [ [ topic.id, creative.id ] ], drained
        assert_equal "cancelled", @task.reload.status
      end

      test "a redelivery whose turn is still with the agent drains nothing" do
        payload = @task.trigger_event_payload.merge(
          "topic" => { "id" => 1 },
          ExecutionFence::HANDOFF_KEY => { "generation" => ExecutionFence.generation(@task), "state" => "started" }
        )
        @task.update!(status: "delegated", trigger_event_payload: payload)

        AgentOrchestrator.stub(:dequeue_next_for_topic, ->(*) { flunk "drained a live delegated turn" }) do
          assert RedeliveredExecution.recover!(@job_id)
        end
      end
    end
  end
end
