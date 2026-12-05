# frozen_string_literal: true

module Collavre
  module AiAgent
    # A prepended suspension (gateway restart, quota) that found the task no
    # longer suspendable unwinds outside AiAgentService#call's CancelledError
    # rescue, so the cleanup that rescue would have run happens here. A newer
    # execution owns the task's status and log; this attempt only takes back
    # its own empty placeholder.
    module LostSuspensionRelease
      private

      def release_lost_suspension(attempt_generation)
        if Orchestration::ExecutionFence.superseded?(@task.reload, attempt_generation)
          @reply_comment.destroy! if @reply_comment && !@streamer&.content_present?
        elsif @task.status == "failed"
          handle_cancelled(action_type: "failed", message: "Task failed externally")
        else
          handle_cancelled
        end
      end
    end
  end
end
