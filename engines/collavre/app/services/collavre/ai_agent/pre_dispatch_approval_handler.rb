# frozen_string_literal: true

module Collavre
  module AiAgent
    # Pauses a turn a pre_dispatch rule asked about (AiAgent::PreDispatchApproval).
    # Same fenced approve/deny surface as a screening pause, under its own
    # pending kind. The record carries the content the owner is asked about
    # and the rules' context, so an approval resumes exactly that turn.
    class PreDispatchApprovalHandler < ScreeningApprovalHandler
      private

      def update_task(error)
        outcome = error.outcome
        @task.update!(status: "pending_approval", pending_tool_call: {
          kind: PreDispatchApproval::PENDING_KIND, tool_name: error.tool_name, tool_call_id: error.tool_call_id,
          content_digest: error.content_digest, comment_id: error.comment_id, approver_id: error.approver.id,
          rule_ids: outcome.rule_ids, contexts: outcome.contexts,
          requested_at: Time.current.iso8601
        })
      end
    end
  end
end
