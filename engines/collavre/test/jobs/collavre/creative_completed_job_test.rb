# frozen_string_literal: true

require "test_helper"
require_relative "../../support/workflow_creative_helper"

module Collavre
  class CreativeCompletedJobTest < ActiveSupport::TestCase
    include WorkflowCreativeHelper
    include ActiveJob::TestHelper

    teardown do
      ActiveJob::Base.queue_adapter = @adapter
      Current.reset
    end

    setup do
      @adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @owner, @agent = users(:one), users(:ai_bot)
      @owner.update!(locale: "en")
      @agent.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
      User.where.not(llm_vendor: nil).update_all(routing_expression: nil)
      Current.user = @owner
      @deck = create_workflow_creative(description: "Checkout deck", data: { "kind" => "deck" })
      Current.user = nil
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.create!(creative: @deck, user: @agent, shared_by: @owner, permission: :write)
      end
      @slides = [ "Problem", "Solution" ].map { |title| create_workflow_creative(description: title, parent: @deck) }
      @template = Pdd::Template.find(@owner)
    end

    test "the deck's template system context supplies both PDD rules" do
      rules = Workflow::Resolver.new(deck_context).rules

      assert_equal [ pdd_rule("approval").id, pdd_rule("sync").id ], rules.map(&:creative_id)
      assert_equal %w[creative_completed github_pr_merged], rules.map(&:event_name)
    end

    test "approving the last slide raises creative_completed for the deck only" do
      clear_enqueued_jobs
      @slides.first.update!(progress: 1.0)
      assert_no_enqueued_jobs(only: CreativeCompletedJob)

      @slides.last.update!(progress: 1.0)

      assert_enqueued_jobs 1, only: CreativeCompletedJob
      assert_enqueued_with(job: CreativeCompletedJob, args: [ @deck.id ])
      assert_equal 1.0, @deck.reload.progress
    end

    test "the approval rule runs on the deck in its Main topic for the deck's agent" do
      approve_all

      execution = perform

      assert_equal pdd_rule("approval").id, execution.rule_id, execution.reason
      assert_equal @deck.id, execution.chain.creative_id
      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
      assert_equal @owner.id, execution.context["workspace_user_id"]
      message = Comment.find(execution.context.dig("invocation", "comment", "id"))
      assert_equal @deck.main_topic, message.topic
      assert_equal @owner.id, message.user_id
      assert message.content.start_with?("@#{@agent.name}: ")
      assert_includes message.content, "Start implementing {{deck_title}}?"
      link = "[Checkout deck](#{Engine.routes.url_helpers.creative_path(@deck.id)})"
      assert message.content.end_with?(I18n.t("collavre.workflow.runtime.creative_completed", link: link))
    end

    test "the approval rule falls back to an agent that only has feedback on the deck" do
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.find_by!(creative: @deck, user: @agent).update!(permission: :feedback)
      end
      approve_all

      execution = perform

      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
    end

    test "the approval rule is sealed when no agent is shared on the deck" do
      perform_enqueued_jobs(only: PermissionCacheJob) { CreativeShare.find_by!(creative: @deck, user: @agent).destroy! }
      approve_all

      execution = perform

      assert_equal "no_eligible_agent", execution.reason
      assert_empty execution.admissions
    end

    test "a completed slide section does not match the deck's direct approval rule" do
      section = create_workflow_creative(description: "Section", parent: @deck)
      create_workflow_creative(description: "Detail", parent: section, progress: 1.0)
      assert section.reload.completed?

      outcome = CreativeCompletedJob.perform_now(section.id)

      assert_nil outcome.workflow_execution_id
      assert_equal 0, Workflow::Execution.count
    end

    test "a retried job recovers its first dispatch" do
      approve_all
      job = CreativeCompletedJob.new(@deck.id)

      assert_difference -> { Workflow::Execution.count } => 1, -> { @deck.comments.count } => 1 do
        2.times { job.perform_now }
      end
    end

    test "a merged PR linked to the deck runs the sync rule for the deck's agent" do
      topic = @deck.topics.create!(name: "Implementation", user: @owner)
      comment = Comment.create!(creative: @deck, topic: topic, user: @owner, content: "PR merged", skip_dispatch: true)
      context = comment.dispatch_payload.except(:chat).merge(
        pull_request: { "number" => 7, "title" => "Checkout", "merged" => true, "repository" => "owner/repo" })

      outcome = SystemEvents::Dispatcher.dispatch_with_outcome("github_pr_merged", context, source: "github_webhook")
      execution = Workflow::Execution.find(outcome.workflow_execution_id)

      assert_equal pdd_rule("sync").id, execution.rule_id
      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
      message = Comment.find(execution.context.dig("invocation", "comment", "id"))
      assert_equal @deck.main_topic, message.topic
      assert_includes message.content, "github_pr_diff"
    end

    test "skips missing, linked, incomplete, rule and inbox creatives and trees without context" do
      approve_all
      linked = create_workflow_creative(description: "", origin: @deck)
      bare = create_workflow_creative(description: "Bare", progress: 1.0)
      inbox = create_workflow_creative(description: "Inbox", progress: 1.0, data: { "kind" => "inbox", "context_ids" => [ @template.id ] })
      rule = pdd_rule("sync")
      rule.update_column(:progress, 1.0)
      open_deck = create_workflow_creative(description: "Open", data: { "context_ids" => [ @template.id ] })

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*) { flunk "must not dispatch" }) do
        [ 0, linked.id, bare.id, inbox.id, rule.id, open_deck.id ].each { |id| CreativeCompletedJob.perform_now(id) }
      end
      assert_equal 0, Workflow::Execution.count
    end

    test "only a transition to 100% of a creative with children in a tree with context enqueues the job" do
      approve_all
      clear_enqueued_jobs
      @deck.update!(description: "Checkout deck, renamed")
      plain = create_workflow_creative(description: "Plain")
      create_workflow_creative(description: "Plain child", parent: plain, progress: 1.0)
      leaf = create_workflow_creative(description: "Leaf", data: { "context_ids" => [ @template.id ] })
      leaf.update!(progress: 1.0)

      assert_no_enqueued_jobs(only: CreativeCompletedJob)
      assert plain.reload.completed?
    end

    private

    def approve_all
      @slides.each { |slide| slide.update!(progress: 1.0) }
      assert @deck.reload.completed?
    end

    def perform
      outcome = CreativeCompletedJob.perform_now(@deck.id)
      Workflow::Execution.find(outcome.workflow_execution_id)
    end

    def deck_context
      { "creative" => { "id" => @deck.id } }
    end

    def pdd_rule(key)
      @template.children.find { |child| child.data["pdd_rule"] == key }
    end

    # Permission caches of new creatives are built by PermissionCacheJob.
    def create_workflow_creative(**attributes)
      perform_enqueued_jobs(only: PermissionCacheJob) { super }
    end
  end
end
