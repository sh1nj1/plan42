# frozen_string_literal: true

require "test_helper"
require_relative "../../support/workflow_creative_helper"

module Collavre
  class CreativeAutomationReferrersTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper
    include WorkflowCreativeHelper

    setup do
      @adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @library = create_rule_container(description: "Library")
      @group = create_workflow_creative(description: "Group", parent: @library)
      clear_enqueued_jobs
    end

    teardown { ActiveJob::Base.queue_adapter = @adapter }

    test "creating a rule refreshes creatives linking it or an ancestor" do
      rule = create_workflow_rule(parent: @group)

      assert_equal [ @library.id, @group.id, rule.id ].sort, enqueued_ids.sort
    end

    test "ordinary creatives and unrelated edits enqueue nothing" do
      doc = create_workflow_creative(description: "Doc", parent: @group)
      doc.update!(description: "Edited")
      @group.update!(description: "Renamed")
      rule = create_workflow_rule(parent: @group)
      clear_enqueued_jobs
      rule.update!(description: "New instruction")

      assert_no_enqueued_jobs(only: AutomationReferrersRefreshJob)
    end

    test "retyping into or out of a rule refreshes referrers" do
      doc = create_workflow_creative(description: "Doc", parent: @group)
      clear_enqueued_jobs
      doc.update!(data: { "kind" => "workflow_rule", "workflow_rule" => { "on" => "comment_created" } })
      assert_includes enqueued_ids, doc.id

      clear_enqueued_jobs
      doc.update!(data: { "note" => "plain" })
      assert_includes enqueued_ids, doc.id
    end

    test "archiving a branch holding rules refreshes referrers" do
      create_workflow_rule(parent: @group)
      clear_enqueued_jobs
      @group.update!(archived_at: Time.current)

      assert_equal [ @library.id, @group.id ].sort, enqueued_ids.sort
    end

    test "moving a rule refreshes the old and the new ancestors" do
      rule = create_workflow_rule(parent: @group)
      other = create_rule_container(description: "Other")
      clear_enqueued_jobs
      rule.update!(parent: other)

      assert_equal [ @library.id, @group.id, other.id, rule.id ].sort, enqueued_ids.sort
    end

    test "destroying a rule refreshes its former ancestors" do
      rule = create_workflow_rule(parent: @group)
      clear_enqueued_jobs
      rule.destroy!

      assert_equal [ @library.id, @group.id, rule.id ].sort, enqueued_ids.sort
    end

    test "destroying a creative without rules enqueues nothing" do
      doc = create_workflow_creative(description: "Doc", parent: @group)
      clear_enqueued_jobs
      doc.destroy!

      assert_no_enqueued_jobs(only: AutomationReferrersRefreshJob)
    end

    test "toggling a disabled context refreshes descendants linking it" do
      parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ @library.id ] })
      clear_enqueued_jobs
      parent.update!(data: parent.data.merge("disabled_context_ids" => [ @library.id ]))

      assert_equal [ [ [ @library.id ], { "within" => parent.id } ] ], disabled_refresh_args

      clear_enqueued_jobs
      parent.update!(data: parent.data.except("disabled_context_ids"))
      assert_equal [ [ [ @library.id ], { "within" => parent.id } ] ], disabled_refresh_args

      clear_enqueued_jobs
      parent.update!(data: parent.data.merge("note" => "unrelated"))
      assert_empty disabled_refresh_args
    end

    test "moving a branch between chains that disable different contexts refreshes its descendants" do
      other = create_rule_container(description: "Other")
      shared = create_rule_container(description: "Shared")
      disabling = create_workflow_creative(description: "Disabling", data: { "disabled_context_ids" => [ @library.id, shared.id ] })
      plain = create_workflow_creative(description: "Plain", data: { "disabled_context_ids" => [ other.id, shared.id ] })
      branch = create_workflow_creative(description: "Branch")
      create_workflow_creative(description: "Child", parent: branch, data: { "context_ids" => [ @library.id ] })
      clear_enqueued_jobs

      branch.update!(parent: disabling)
      assert_equal [ [ [ @library.id, shared.id ].sort, { "within" => branch.id } ] ], disabled_refresh_args.map { |ids, opts| [ ids.sort, opts ] }

      clear_enqueued_jobs
      branch.update!(parent: plain)
      assert_equal [ [ [ @library.id, other.id ].sort, { "within" => branch.id } ] ], disabled_refresh_args.map { |ids, opts| [ ids.sort, opts ] }

      clear_enqueued_jobs
      branch.update!(parent: nil)
      assert_equal [ [ [ other.id, shared.id ].sort, { "within" => branch.id } ] ], disabled_refresh_args.map { |ids, opts| [ ids.sort, opts ] }
    end

    test "moving a branch between chains disabling the same contexts enqueues nothing" do
      first = create_workflow_creative(description: "First", data: { "disabled_context_ids" => [ @library.id ] })
      second = create_workflow_creative(description: "Second", data: { "disabled_context_ids" => [ @library.id ] })
      branch = create_workflow_creative(description: "Branch", parent: first)
      clear_enqueued_jobs

      branch.update!(parent: second)
      assert_empty disabled_refresh_args

      clear_enqueued_jobs
      Creative.transaction do
        branch.update!(parent: nil)
        branch.update!(parent: second)
      end
      assert_empty disabled_refresh_args
    end

    private

    def disabled_refresh_args
      enqueued_jobs.select { |job| job["job_class"] == AutomationReferrersRefreshJob.name }
        .map { |job| job["arguments"] }
        .select { |args| args.size > 1 }
        .map { |ids, options| [ ids, options.except("_aj_ruby2_keywords", "_aj_symbol_keys") ] }
    end

    def enqueued_ids
      enqueued_jobs.select { |job| job["job_class"] == AutomationReferrersRefreshJob.name }
        .flat_map { |job| job["arguments"].first }.uniq
    end
  end
end
