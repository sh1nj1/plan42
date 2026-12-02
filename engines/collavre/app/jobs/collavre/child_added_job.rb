# frozen_string_literal: true

module Collavre
  # Raises the child_added event for a creative created under, or moved into,
  # a parent. Only workflow rules answer it (the event is rule-only), and the
  # new child is where the rule runs, as with Drop Trigger.
  class ChildAddedJob < ApplicationJob
    SOURCE = "child_added"

    queue_as :default

    def perform(creative_id, parent_id)
      creative = Creative.active.find_by(id: creative_id)
      parent = Creative.find_by(id: parent_id)
      return unless creative && parent && creative.parent_id == parent.id
      return if creative.workflow_rule? || creative.inbox? || parent.inbox?

      context = event_context(creative, parent)
      # No inherited context means no rule can apply.
      return if Workflow::Resolver.new(context).start_point_ids.empty?

      SystemEvents::Dispatcher.dispatch_with_outcome(
        "child_added", context, source: SOURCE, invocation: { source: SOURCE, job_id: job_id }
      )
    end

    private

    def event_context(creative, parent)
      {
        "creative" => { "id" => creative.id, "description" => creative.description },
        "parent" => { "id" => parent.id, "description" => parent.description }
      }
    end
  end
end
