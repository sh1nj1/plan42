# frozen_string_literal: true

module Collavre
  # Runs the post_response hook rules for an agent's finished reply
  # (Workflow::PostResponseHooks). Hooks are side effects after the reply, so a
  # failure is logged and recorded, never raised back into the reply path.
  class WorkflowPostResponseJob < ApplicationJob
    queue_as :default

    def perform(comment_id, task_id = nil)
      comment = Comment.find_by(id: comment_id)
      return unless comment&.user&.ai_user?

      Workflow::PostResponseHooks.new(comment, task: task_id && Task.find_by(id: task_id)).call
    end
  end
end
