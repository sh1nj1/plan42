# frozen_string_literal: true

require "test_helper"
require_relative "../../support/workflow_creative_helper"

module Collavre
  class AutomationReferrersRefreshJobTest < ActiveJob::TestCase
    include WorkflowCreativeHelper

    setup do
      @adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
    end

    teardown { ActiveJob::Base.queue_adapter = @adapter }

    test "re-broadcasts only creatives whose own contexts link a changed node" do
      library = create_workflow(description: "Library")
      linking = create_workflow_creative(description: "Linking", data: { "context_ids" => [ library.id ] })
      create_workflow_creative(description: "Other", data: { "context_ids" => [ linking.id ] })
      create_workflow_creative(description: "Plain")
      clear_enqueued_jobs

      AutomationReferrersRefreshJob.perform_now([ library.id ])

      broadcast = enqueued_jobs.select { |job| job["job_class"] == CreativeBroadcastJob.name }
      assert_equal [ [ linking.id, "updated" ] ], broadcast.map { |job| job["arguments"].first(2) }
    end

    test "within limits the refresh to the creative's descendants" do
      library = create_workflow(description: "Library")
      parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ library.id ] })
      child = create_workflow_creative(description: "Child", parent: parent, data: { "context_ids" => [ library.id ] })
      create_workflow_creative(description: "Outside", data: { "context_ids" => [ library.id ] })
      clear_enqueued_jobs

      AutomationReferrersRefreshJob.perform_now([ library.id ], within: parent.id)

      broadcast = enqueued_jobs.select { |job| job["job_class"] == CreativeBroadcastJob.name }
      assert_equal [ [ child.id, "updated" ] ], broadcast.map { |job| job["arguments"].first(2) }
    end

    test "does nothing without ids" do
      assert_nothing_raised { AutomationReferrersRefreshJob.perform_now([]) }
    end
  end
end
