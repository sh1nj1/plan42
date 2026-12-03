# frozen_string_literal: true

require "test_helper"
require_relative "../../support/workflow_creative_helper"

module Collavre
  class ChildAddedJobTest < ActiveSupport::TestCase
    include WorkflowCreativeHelper

    teardown { ActiveJob::Base.queue_adapter = @adapter }

    setup do
      @adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @owner, @agent = users(:one), users(:ai_bot)
      @agent.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
      @rules = create_rule_container(description: "Rules")
      @parent = create_workflow_creative(description: "Inbox stage", data: { "context_ids" => [ @rules.id ] })
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.create!(creative: @parent, user: @agent, shared_by: @owner, permission: :write)
      end
      @child = create_workflow_creative(description: "<p>New <b>task</b></p>", parent: @parent)
    end

    test "a matching rule runs on the new child with the added item appended" do
      rule = child_added_rule

      execution = perform

      assert_equal rule.id, execution.rule_id, execution.reason
      assert_equal @child.id, execution.chain.creative_id
      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
      message = instruction(execution)
      assert_equal @child.main_topic, message.topic
      assert_equal @child.user_id, message.user_id
      link = "[New task](#{Collavre::Engine.routes.url_helpers.creative_path(@child.id)})"
      assert_equal "@#{@agent.name}: Triage it\n\n#{I18n.t('collavre.workflow.runtime.child_added', link: link)}", message.content
      assert_nil execution.reason
      assert_nil LoopState.read(@child, topic: message.topic)
    end

    test "an inherited agent is eligible before the new child's permission cache is built" do
      child_added_rule
      child = Creative.create!(user: @owner, description: "Fresh", progress: 0.0, parent: @parent)
      assert_not child.has_permission?(@agent, :feedback)

      execution = perform(child)

      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
      assert_nil Current.authoritative_permissions
    end

    test "a retried job recovers its first dispatch" do
      child_added_rule
      job = ChildAddedJob.new(@child.id, @parent.id)

      assert_difference -> { Workflow::Execution.count } => 1, -> { @child.comments.count } => 1 do
        2.times { job.perform_now }
      end
    end

    test "without a matching rule nobody answers, not even ordinary routing" do
      @agent.update!(routing_expression: "true")
      create_workflow_rule(parent: @rules, handler: { "type" => "agent", "agent_ids" => [ @agent.id ] })

      assert_no_difference [ "Workflow::Execution.count", "Task.count", "Comment.count" ] do
        assert_no_enqueued_jobs(only: AiAgentJob) { ChildAddedJob.perform_now(@child.id, @parent.id) }
      end
    end

    test "skips rules, inboxes, moved or missing creatives and trees without context" do
      rule = child_added_rule
      inbox = create_workflow_creative(description: "Inbox", data: { "kind" => "inbox", "context_ids" => [ @rules.id ] })
      in_inbox = create_workflow_creative(description: "Notice", parent: inbox)
      other = create_workflow_creative(description: "Other")
      bare_parent = create_workflow_creative(description: "Plain")
      bare_child = create_workflow_creative(description: "Plain child", parent: bare_parent)

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*) { flunk "must not dispatch" }) do
        ChildAddedJob.perform_now(rule.id, @rules.id)
        ChildAddedJob.perform_now(in_inbox.id, inbox.id)
        ChildAddedJob.perform_now(@child.id, other.id)
        ChildAddedJob.perform_now(0, @parent.id)
        ChildAddedJob.perform_now(@child.id, 0)
        ChildAddedJob.perform_now(bare_child.id, bare_parent.id)
      end
      inbox.update_column(:data, { "context_ids" => [ @rules.id ] })
      in_inbox.update_column(:data, { "kind" => "inbox" })
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*) { flunk "must not dispatch" }) do
        ChildAddedJob.perform_now(in_inbox.id, inbox.id)
      end
      assert_equal 0, Workflow::Execution.count
    end

    test "scope direct fires only under the creative that linked the context" do
      child_added_rule("when" => { "scope" => "direct" })
      grandchild = create_workflow_creative(description: "Nested", parent: @child)

      assert_nil ChildAddedJob.perform_now(grandchild.id, @child.id).workflow_execution_id
      assert perform

      @rules.children.first.update!(data: { "kind" => "workflow_rule",
        "workflow_rule" => { "on" => "child_added", "when" => { "scope" => "subtree" }, "handler" => { "type" => "human" } } })
      assert ChildAddedJob.perform_now(grandchild.id, @child.id).workflow_execution_id
    end

    test "a linked creative placed under the parent runs the parent's rule, as Drop Trigger did" do
      child_added_rule("when" => { "scope" => "direct" })
      origin = create_workflow_creative(description: "Origin elsewhere")
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.create!(creative: origin, user: @agent, shared_by: @owner, permission: :write)
      end
      link = create_workflow_creative(description: "Link", parent: @parent, origin:, user: users(:two))

      execution = perform(link)

      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
      assert_equal origin.id, execution.chain.creative_id
      assert_equal link.id, execution.context.dig("placement", "id")
      message = instruction(execution)
      assert_equal origin, message.creative
      assert_equal [ users(:two).id, users(:two).id ], [ message.user_id, execution.context.dig("placement", "user_id") ]
      assert_equal users(:two).id, execution.context["workspace_user_id"], "the link's owner, not the origin's, is the principal"
      helpers = Collavre::Engine.routes.url_helpers
      stage = I18n.t("collavre.workflow.runtime.child_added_stage", link: "[Inbox stage](#{helpers.creative_path(@parent.id)})")
      assert_equal "#{I18n.t('collavre.workflow.runtime.child_added', link: "[Origin elsewhere](#{helpers.creative_path(origin.id)})")}\n#{stage}",
        message.content.split("\n\n").second
    end

    test "until_done starts a rule loop on the instruction that later turns continue" do
      rule = child_added_rule("run" => { "mode" => "until_done", "max" => 3, "cooldown" => 0 })

      execution = perform
      message = instruction(execution)
      topic = message.topic
      config = LoopState.read(@child, topic: topic)

      assert_includes message.content, I18n.t("collavre.trigger_loop.instructions").strip
      assert_equal [ "rule", "running", rule.id, @agent.id, 3, 0, message.id ],
        config.values_at("source", "state", "rule_id", "agent_id", "max_iterations", "cooldown_seconds", "start_comment_id")
      assert_equal "Triage it", config["goal"]
      assert_equal @owner.id, config["workspace_user_id"], "the child's owner is the loop's principal"
      assert_equal message.id, config["current_comment_id"]
      assert @child.rule_loop?(topic: topic)
      assert @child.trigger_loop_enabled?(topic: topic)
      assert_equal @agent, @child.trigger_loop_agent(topic: topic)
      assert_equal @parent, @child.trigger_loop_context(topic: topic)
      assert KeepLoop.turn?(Task.new(trigger_event_name: "child_added"))
      assert KeepLoop.turn?(Task.new(trigger_event_name: "workflow_step_completed"))

      CreativeShare.where(creative: @parent, user: @agent).destroy_all
      CreativeSharesCache.where(creative: @parent, user: @agent).delete_all
      assert_nil @child.reload.trigger_loop_agent(topic: topic)
    end

    test "until_done is refused while another loop owns the topic" do
      child_added_rule("run" => { "mode" => "until_done" })
      seed_loop!(@child, TriggerLoopConfig.build(@child.main_topic.id, source: "keep", state: "running"),
        topic: @child.main_topic)

      assert_no_difference [ "Comment.count", "Task.count" ] do
        assert_equal "loop_busy", perform.reason
      end
      assert_equal "keep", LoopState.read(@child, topic: @child.main_topic)["source"]
    end

    test "until_done is refused when another loop takes the topic during admission" do
      child_added_rule("run" => { "mode" => "until_done" })
      answers = [ false, true, true ]
      LoopState.stub(:active_in?, ->(_topic) { answers.shift }) do
        assert_no_difference "Comment.count" do
          assert_equal "loop_busy", perform.reason
        end
      end
    end

    test "a failed or stopped until_done turn hands the rule loop back to the user" do
      child_added_rule("run" => { "mode" => "until_done", "cooldown" => 0 })
      %w[failed cancelled].each do |status|
        child = create_workflow_creative(description: "Item #{status}", parent: @parent)
        execution = perform(child)
        topic = instruction(execution).topic
        task = rule_turn(execution, child)

        task.update!(status: status)

        assert_equal "awaiting_user", LoopState.read(child, topic: topic)["state"], status
        refute LoopState.active_in?(topic), status
      end
    end

    test "a rule loop left without an owner is handed back to the user by reconciliation" do
      child_added_rule("run" => { "mode" => "until_done", "cooldown" => 0 })
      execution = perform
      topic = instruction(execution).topic
      task = rule_turn(execution, @child)
      clear_enqueued_jobs

      KeepLoopReconcileJob.perform_now
      assert_equal "running", LoopState.read(@child, topic: topic)["state"]
      task.update_columns(status: "done")
      travel(16.minutes) { KeepLoopReconcileJob.perform_now }

      assert_equal "awaiting_user", LoopState.read(@child, topic: topic)["state"]
    end

    test "topic_seed branch_main opens the named topic from the Main conversation" do
      child_added_rule("topic_name" => "Triage", "topic_seed" => "branch_main")
      @child.comments.create!(topic: @child.main_topic, user: @owner, content: "Earlier note", skip_dispatch: true)

      message = instruction(perform)

      assert_equal "Triage", message.topic.name
      assert_equal @child.main_topic.id, message.topic.source_topic_id
      assert_equal [ "Earlier note", message.content ], message.topic.comments.order(:id).pluck(:content)
    end

    test "topic_seed branch_main starts an empty topic when Main is empty and never branches Main" do
      child_added_rule("topic_name" => "Triage", "topic_seed" => "branch_main")
      assert_equal [ "Triage", nil ], instruction(perform).topic.slice(:name, :source_topic_id).values

      @rules.children.first.update!(data: { "kind" => "workflow_rule", "workflow_rule" => {
        "on" => "child_added", "topic_seed" => "branch_main", "handler" => { "type" => "agent", "agent_ids" => [ @agent.id ] } } })
      other = create_workflow_creative(description: "Second", parent: @parent)
      assert_equal "Main", instruction(perform(other)).topic.name
    end

    test "an auto rule falls back to the parent's write agent when routing finds nobody" do
      @agent.update!(endpoint_health_status: :offline)
      child_added_rule("handler" => { "type" => "agent" })

      execution = perform

      assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
    end

    test "an auto rule without a write agent on the parent has no responder" do
      CreativeShare.where(creative: @parent, user: @agent).update_all(permission: CreativeShare.permissions[:feedback])
      CreativeSharesCache.where(creative: @parent, user: @agent).update_all(permission: CreativeSharesCache.permissions[:feedback])
      child_added_rule("handler" => { "type" => "agent" })

      assert_equal "no_eligible_agent", perform.reason
    end

    test "a step the rule emits keeps the child owner's workspace principal" do
      child_added_rule("emits" => "workflow_step_completed")

      execution = perform
      row = execution.admissions.first!
      task = Task.create!(name: "Triage", agent: @agent, creative: @child, topic_id: instruction(execution).topic_id,
        status: "running", trigger_event_name: "child_added", trigger_event_payload: row.context,
        workflow_execution_id: execution.id)
      reply = Comment.create!(creative: @child, topic_id: task.topic_id, user: @agent, task: task,
        content: "Triaged", skip_dispatch: true)
      task.task_actions.create!(action_type: "reply_created", status: "done", payload: { "comment_id" => reply.id })
      task.update!(status: "done")
      Workflow::Settlement.new(execution).call

      assert_equal @owner.id, execution.outboxes.find_by!(key: "child").context["workspace_user_id"]
    end

    test "an AI-owned child carries no workspace principal" do
      child_added_rule
      @child.update_column(:user_id, @agent.id)

      assert_not perform.context.key?("workspace_user_id")
    end

    test "a human rule hands off to the child's owner" do
      child_added_rule("handler" => { "type" => "human" })

      execution = perform

      assert_equal "human_handoff", execution.reason
      assert_equal @child.user_id, execution.owner_id
    end

    private

    # Permission caches of new creatives are built by PermissionCacheJob.
    def create_workflow_creative(**attributes)
      perform_enqueued_jobs(only: PermissionCacheJob) { super }
    end

    def child_added_rule(extra = {})
      payload = { "on" => "child_added", "handler" => { "type" => "agent", "agent_ids" => [ @agent.id ] } }.deep_merge(extra)
      payload["handler"] = extra["handler"] if extra.key?("handler")
      create_workflow_creative(description: "Triage it", parent: @rules,
        data: { "kind" => "workflow_rule", "workflow_rule" => payload })
    end

    def perform(child = @child)
      outcome = ChildAddedJob.perform_now(child.id, @parent.id)
      Workflow::Execution.find(outcome.workflow_execution_id)
    end

    def rule_turn(execution, child)
      Task.create!(name: "Triage", agent: @agent, creative: child, topic_id: instruction(execution).topic_id,
        status: "running", trigger_event_name: "child_added", trigger_event_payload: execution.admissions.first!.context,
        workflow_execution_id: execution.id)
    end

    def instruction(execution)
      Comment.find(execution.context.dig("invocation", "comment", "id"))
    end
  end
end
