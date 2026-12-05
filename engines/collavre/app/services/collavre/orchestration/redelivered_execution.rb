# frozen_string_literal: true

module Collavre
  module Orchestration
    # A job that runs a second time under the same Active Job id.
    #
    # Solid Queue gives a claimed job back to the ready queue, without recording
    # a failure, when its worker stops before the job finishes: graceful
    # deregistration, or the supervisor releasing claims after its shutdown
    # timeout forced the worker down during a deploy. The job then simply runs
    # again on the new worker. RecoverInterruptedTasksJob only acts on failed
    # executions, so it never sees this case, and the re-run used to be refused
    # as a duplicate of the task its own first run left `running` — finishing
    # the job and stranding that task, with its topic slot, until stuck
    # detection.
    #
    # A job runs again only after its claim is gone, so the attempt it stamped
    # on its task is dead. Recover that attempt exactly like a crashed owner:
    # suspend with server_restart, tombstone the job id, resume.
    module RedeliveredExecution
      module_function

      # @return [Boolean] true when an earlier run of this job already owns a
      #   task, so this run must not dispatch anything itself.
      def recover!(job_id)
        task = Task.where.not(status: %w[pending failed])
                   .find_by("trigger_event_payload->>'#{ExecutionFence::JOB_KEY}' = ?", job_id.to_s)
        # No task: first run. Pending: a queue retry reclaimed the row for this
        # run (TaskResumer.reclaim_for_retry!) and AiAgentJob picks it up.
        # Failed: left to the queue-retry rules, which decide whether a failed
        # attempt may run again.
        return false unless task

        outcome = task.with_lock do
          next unless ExecutionFence.retryable?(task, job_id) && task.status.in?(%w[running delegated])

          TaskResumer.suspend!(task, reason: "server_restart").tap do |result|
            next unless result

            RetiredTaskExecution.create_or_find_by!(execution_job_id: job_id.to_s)
            # Set the earlier attempt aside in the same lock that suspends it.
            # Should its thread still be unwinding, every write it makes is
            # fenced on this generation and now finds itself superseded, so it
            # cannot fail, finish or settle the turn recovered here.
            task.update_columns(trigger_event_payload: ExecutionFence.retire_attempt(task.trigger_event_payload))
          end
        end
        Rails.logger.warn(
          "[AiAgentJob] Redelivered job #{job_id} for task #{task.id} (status=#{task.status}): " \
          "#{outcome ? "recovered earlier attempt (#{outcome})" : 'earlier run already settled, skipping'}"
        )
        if outcome == :suspended
          TaskResumer.resume!(task.reload)
        elsif outcome.nil?
          drain_settled!(task.reload)
        end
        true
      end

      # The earlier run settled without its own ensure — Stop ended it while no
      # worker held the job, then this run claimed it, so Stop took this worker
      # for the live owner and left the drain to it. Hand back the agent slot
      # and drain the topic; both are idempotent if someone already did.
      def drain_settled!(task)
        return unless task.status.in?(%w[done failed cancelled escalated])

        ResourceTracker.for(task.agent).release!(task.id) if task.agent
        return unless task.trigger_event_payload.is_a?(Hash) && task.trigger_event_payload.key?("topic")

        AgentOrchestrator.dequeue_next_for_topic(task.topic_id, task.creative_id)
      end
    end
  end
end
