# frozen_string_literal: true

module Collavre
  # Raises the creative_completed event for a creative whose rolled-up
  # progress just reached 100%, e.g. a PDD deck whose last slide was approved.
  # Only workflow rules answer it (the event is rule-only), and the completed
  # creative is where the rule runs.
  class CreativeCompletedJob < ApplicationJob
    SOURCE = "creative_completed"

    queue_as :default

    def perform(creative_id)
      creative = Creative.active.find_by(id: creative_id)
      return unless creative && creative.origin_id.nil? && creative.completed?
      return if creative.workflow_rule? || creative.inbox?

      context = event_context(creative)
      # No inherited context means no rule can apply.
      return if Workflow::Resolver.new(context).start_point_ids.empty?

      SystemEvents::Dispatcher.dispatch_with_outcome(
        "creative_completed", context, source: SOURCE, invocation: { source: SOURCE, job_id: job_id }
      )
    end

    private

    # The instruction speaks for the creative's owner, whose human principal
    # travels with the event like child_added's.
    def event_context(creative)
      context = { "creative" => { "id" => creative.id, "description" => creative.description, "progress" => creative.progress } }
      owner = creative.user
      context["workspace_user_id"] = owner.id if owner && !owner.ai_user?
      context
    end
  end
end
