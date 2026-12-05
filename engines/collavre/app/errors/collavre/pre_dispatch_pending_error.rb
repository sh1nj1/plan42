# frozen_string_literal: true

module Collavre
  # A turn a pre_dispatch rule asked about. It waits on the agent owner's
  # decision through the approval-gate surface
  # (AiAgent::PreDispatchApprovalHandler), bound to the content it was asked
  # about. Kept apart from ScreeningPendingError: neither answer stands in for
  # the other.
  class PreDispatchPendingError < ApprovalGatePendingError
    attr_reader :content_digest, :outcome, :comment_id, :execution_generation

    def initialize(task:, approver:, question:, content_digest:, outcome:, comment_id: nil, execution_generation: nil)
      super(tool_call: { "id" => "pre-dispatch-#{SecureRandom.uuid}", "name" => "pre_dispatch_hook", "arguments" => {} },
            task: task, question: question, approver: approver, messages: [])
      @content_digest = content_digest
      @outcome = outcome
      @comment_id = comment_id
      @execution_generation = execution_generation
    end
  end
end
