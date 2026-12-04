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

      # The new child's permission cache is rebuilt by a separate worker, so
      # agent eligibility is read from current shares instead of that cache.
      Current.set(authoritative_permissions: true) do
        SystemEvents::Dispatcher.dispatch_with_outcome(
          "child_added", context, source: SOURCE, invocation: { source: SOURCE, job_id: job_id }
        )
      end
    end

    private

    # The instruction speaks for the child's owner, so the owner's human
    # principal travels with the event and every step it emits keeps the
    # owner's workspace. A linked child's conversation lives on its origin, so
    # the rule runs there, while rules still resolve from where the link was
    # placed (+placement+), and the instruction speaks for the link's owner,
    # as Drop Trigger did.
    def event_context(creative, parent)
      target = creative.effective_origin(Set.new)
      context = {
        "creative" => { "id" => target.id, "description" => creative.description },
        "parent" => { "id" => parent.id, "description" => parent.description }
      }
      context["placement"] = { "id" => creative.id, "user_id" => creative.user_id } unless target.id == creative.id
      # Linkable#user answers the origin's owner, so the placement's own
      # persisted owner is read instead, matching the instruction's author.
      owner = User.find_by(id: creative.user_id)
      context["workspace_user_id"] = owner.id if owner && !owner.ai_user?
      context
    end
  end
end
