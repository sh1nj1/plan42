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
    end
  end
end
