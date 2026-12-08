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
      library = create_rule_container(description: "Library")
      linking = create_workflow_creative(description: "Linking", data: { "context_ids" => [ library.id ] })
      create_workflow_creative(description: "Other", data: { "context_ids" => [ linking.id ] })
      create_workflow_creative(description: "Plain")
      clear_enqueued_jobs

      AutomationReferrersRefreshJob.perform_now([ library.id ])

      broadcast = enqueued_jobs.select { |job| job["job_class"] == CreativeBroadcastJob.name }
      assert_equal [ [ linking.id, "updated" ] ], broadcast.map { |job| job["arguments"].first(2) }
    end

    test "re-broadcasts creatives linking a changed node as a system context, with its rule count" do
      library = create_rule_container(description: "PDD template")
      create_workflow_rule(parent: library)
      deck = create_workflow_creative(description: "Deck", data: { "system_context_ids" => [ library.id ] })
      clear_enqueued_jobs

      AutomationReferrersRefreshJob.perform_now([ library.id ])

      broadcast = enqueued_jobs.select { |job| job["job_class"] == CreativeBroadcastJob.name }
      assert_equal [ [ deck.id, "updated" ] ], broadcast.map { |job| job["arguments"].first(2) }
      assert_equal 1, Creatives::AutomationIndex.new([ deck ]).payload_for(deck)[:rule_count]
    end

    test "within limits the refresh to the creative's descendants" do
      library = create_rule_container(description: "Library")
      parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ library.id ] })
      child = create_workflow_creative(description: "Child", parent: parent, data: { "context_ids" => [ library.id ] })
      create_workflow_creative(description: "Outside", data: { "context_ids" => [ library.id ] })
      clear_enqueued_jobs

      AutomationReferrersRefreshJob.perform_now([ library.id ], within: parent.id)

      broadcast = enqueued_jobs.select { |job| job["job_class"] == CreativeBroadcastJob.name }
      assert_equal [ [ child.id, "updated" ] ], broadcast.map { |job| job["arguments"].first(2) }
    end

    test "a moved branch's descendants pinning a newly disabled context are re-broadcast" do
      library = create_rule_container(description: "Library")
      create_workflow_rule(parent: library)
      disabling = create_workflow_creative(description: "Disabling", data: { "disabled_context_ids" => [ library.id ] })
      branch = create_workflow_creative(description: "Branch")
      child = create_workflow_creative(description: "Child", parent: branch, data: { "context_ids" => [ library.id ] })
      assert_equal 1, Creatives::AutomationIndex.new([ child ]).payload_for(child)[:rule_count]

      branch.update!(parent: disabling)
      clear_enqueued_jobs
      AutomationReferrersRefreshJob.perform_now([ library.id ], within: branch.id)

      broadcast = enqueued_jobs.select { |job| job["job_class"] == CreativeBroadcastJob.name }
      assert_equal [ [ child.id, "updated" ] ], broadcast.map { |job| job["arguments"].first(2) }
      assert_nil Creatives::AutomationIndex.new([ child.reload ]).payload_for(child)
    end

    test "does nothing without ids" do
      assert_nothing_raised { AutomationReferrersRefreshJob.perform_now([]) }
    end
  end
end
