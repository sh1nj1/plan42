# frozen_string_literal: true

module Collavre
  # Drop Trigger is now a child_added workflow rule (see
  # docs/workflow_rule_editor.md). This no-op stays for one release so jobs
  # enqueued before the upgrade drain without error.
  # TODO: delete this class in the next release.
  class DropTriggerJob < ApplicationJob
    queue_as :default

    def perform(parent_creative_id, child_creative_id)
      Rails.logger.info(
        "[DropTriggerJob] Ignored legacy job for parent=#{parent_creative_id} child=#{child_creative_id}: " \
        "Drop Trigger runs as a child_added workflow rule"
      )
    end
  end
end
