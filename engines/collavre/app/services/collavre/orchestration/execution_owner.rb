# frozen_string_literal: true

module Collavre
  module Orchestration
    # Whether a Solid Queue worker still owns the job running a task's current
    # attempt (ExecutionFence::JOB_KEY).
    #
    # A `running` task normally has a live worker whose AiAgentJob ensure block
    # gives back the agent slot and drains the topic queue. When that worker is
    # gone — a deploy shut it down mid-turn — nobody will, and whoever ends the
    # task has to do it instead.
    module ExecutionOwner
      module_function

      # Unknown owners (no queue, or a task started before ownership was
      # recorded) count as alive: guessing "dead" would drain under a worker
      # that may still be running.
      def alive?(task)
        return true unless defined?(SolidQueue::Job)

        job_id = task.trigger_event_payload.is_a?(Hash) && task.trigger_event_payload[ExecutionFence::JOB_KEY]
        return true if job_id.blank?

        job = SolidQueue::Job.find_by(active_job_id: job_id, class_name: "Collavre::AiAgentJob")
        claim = job&.claimed_execution
        return false unless claim

        heartbeat = claim.process&.last_heartbeat_at
        heartbeat.present? && heartbeat > SolidQueue.process_alive_threshold.ago
      end
    end
  end
end
