# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class ExecutionOwnerTest < ActiveSupport::TestCase
      setup do
        @agent = users(:ai_bot)
        @job = SolidQueue::Job.enqueue(AiAgentJob.new(@agent.id, "comment_created", {}))
        @task = Task.create!(name: "Owned turn", agent: @agent, status: "running",
          trigger_event_payload: { "execution_job_id" => @job.active_job_id })
        @process = SolidQueue::Process.register(kind: "Worker", name: SecureRandom.uuid, pid: 123,
          hostname: "worker.example.test")
      end

      def claim!
        @job.ready_execution&.destroy!
        SolidQueue::ClaimedExecution.create!(job: @job, process: @process)
      end

      test "a claim held by a heartbeating worker is alive" do
        claim!
        assert ExecutionOwner.alive?(@task)
      end

      test "a claim whose worker stopped heartbeating is not alive" do
        claim!
        @process.update!(last_heartbeat_at: (SolidQueue.process_alive_threshold + 1.minute).ago)
        assert_not ExecutionOwner.alive?(@task)
      end

      test "a released or finished job is not alive" do
        assert_not ExecutionOwner.alive?(@task), "ready (released) job has no owner"

        @job.ready_execution.destroy!
        @job.update!(finished_at: Time.current)
        assert_not ExecutionOwner.alive?(@task), "finished job has no owner"
      end

      test "a job id the queue never saw is assumed alive" do
        # AiAgentJob.perform_now inside another queued job (approval-gate
        # resume, inline replay, workflow materialization) stamps an id with
        # no SolidQueue::Job row while its enclosing worker is still running.
        inline = AiAgentJob.new(@agent.id, "comment_created", {})
        @task.update!(trigger_event_payload: { "execution_job_id" => inline.job_id })
        assert ExecutionOwner.alive?(@task)
      end

      test "an unrecorded owner is assumed alive" do
        @task.update!(trigger_event_payload: {})
        assert ExecutionOwner.alive?(@task)

        @task.trigger_event_payload = nil
        assert ExecutionOwner.alive?(@task)
      end
    end
  end
end
