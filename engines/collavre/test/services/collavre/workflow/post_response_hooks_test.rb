# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Workflow
    class PostResponseHooksTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper

      PR_PATTERN = 'https://github\.com/[\w.-]+/[\w.-]+/pull/\d+'

      # Records each call and answers like MetaToolService.
      class FakeMetaTool
        attr_reader :calls

        def initialize(response = nil, &block)
          @calls = []
          @response = response
          @block = block
        end

        def new = self

        def call(action:, tool_name:, arguments:)
          @calls << { action: action, tool_name: tool_name, arguments: arguments, user: Current.user }
          return @block.call if @block

          @response || { tool: { name: tool_name }, result: { ok: true } }
        end
      end

      setup do
        # Replies with links queue a link preview; it must not reach the network.
        stub_request(:get, %r{\Ahttps://github\.com/}).to_return(status: 404)
        @agent = users(:ai_bot)
        @container = create_rule_container
        @rule = create_workflow_rule(parent: @container, event: "post_response",
          handler: { "type" => "tool", "name" => "pr_monitor",
                     "arguments" => { "topic_id" => "{{ topic.id }}", "pr_url" => "{{ match }}" } })
        set_conditions(@rule, "body_pattern" => PR_PATTERN)
        @target = create_workflow_creative(description: "Work", data: { "context_ids" => [ @container.id ] })
        @topic = Topic.create!(creative: @target, name: "PR work", user: users(:one))
        @task = Task.create!(name: "Reply", status: "done", agent: @agent, creative: @target, topic_id: @topic.id)
        @comment = reply("Opened https://github.com/acme/app/pull/12 and https://github.com/acme/app/pull/13, " \
                         "again https://github.com/acme/app/pull/12")
      end

      test "runs the tool once per distinct match as the replying agent and records the result" do
        tool = FakeMetaTool.new

        results = run_hooks(tool)

        assert_equal [ @rule.id ], results.keys
        assert_equal %w[allow allow], results[@rule.id].map(&:decision)
        assert_equal [
          { "topic_id" => @topic.id, "pr_url" => "https://github.com/acme/app/pull/12" },
          { "topic_id" => @topic.id, "pr_url" => "https://github.com/acme/app/pull/13" }
        ], tool.calls.map { |call| call[:arguments] }
        assert_equal [ "run" ], tool.calls.map { |call| call[:action] }.uniq
        assert_equal [ @agent ], tool.calls.map { |call| call[:user] }.uniq
        assert_equal({ "ok" => true }, results[@rule.id].first.output["result"])

        action = @task.task_actions.find_by!(action_type: PostResponseHooks::ACTION_TYPE)
        assert_equal "done", action.status
        assert_equal({ "rule_id" => @rule.id, "comment_id" => @comment.id, "event" => "post_response", "tool" => "pr_monitor" },
                     action.payload)
        assert_equal 2, action.result["results"].size
      end

      test "a rule runs once per reply even when the job is retried" do
        tool = FakeMetaTool.new
        run_hooks(tool)

        assert_equal({}, run_hooks(tool))
        assert_equal 2, tool.calls.size
        assert_equal 1, @task.task_actions.where(action_type: PostResponseHooks::ACTION_TYPE).count
      end

      test "every matching hook rule runs, unmatched and routed rules do not" do
        once = create_workflow_rule(parent: @container, event: "post_response", sequence: 5,
          handler: { "type" => "tool", "name" => "pr_monitor", "arguments" => { "pr_url" => "fixed", "topic_id" => 1 } })
        vouch(once)
        unmatched = create_workflow_rule(parent: @container, event: "post_response", sequence: 6,
          handler: { "type" => "tool", "name" => "pr_monitor" })
        set_conditions(unmatched, "body_contains" => [ "never present" ])
        create_workflow_rule(parent: @container, event: "comment_created", sequence: 7)
        tool = FakeMetaTool.new

        results = run_hooks(tool)

        assert_equal [ @rule.id, once.id ], results.keys
        assert_equal [ { "pr_url" => "fixed", "topic_id" => 1 } ], results[once.id].map { |result| result.output["arguments"] }
      end

      test "a reply without context rules runs nothing" do
        lone = create_workflow_creative(description: "No context")
        comment = lone.comments.create!(content: "https://github.com/a/b/pull/1", user: @agent)

        assert_equal({}, PostResponseHooks.new(comment).call)
      end

      test "a tool error is recorded as a failed hook" do
        results = run_hooks(FakeMetaTool.new({ error: "Not authorized" }))

        assert_equal [ "error" ], results[@rule.id].map(&:decision).uniq
        assert_equal "Not authorized", results[@rule.id].first.reason
        assert_equal "failed", @task.task_actions.find_by!(action_type: PostResponseHooks::ACTION_TYPE).status
      end

      test "a raising tool becomes an error result" do
        results = run_hooks(FakeMetaTool.new { raise "boom" })

        assert_equal %w[error error], results[@rule.id].map(&:decision)
        assert_equal "boom", results[@rule.id].first.reason
      end

      test "an argument that cannot be cast to the parameter type is an error" do
        save_rule(@rule, @rule.data["workflow_rule"].deep_merge("handler" => { "arguments" => { "topic_id" => "{{ match }}" } }))

        results = run_hooks(FakeMetaTool.new)

        assert_equal "error", results[@rule.id].first.decision
      end

      test "a tool that needs human approval is skipped" do
        tool = FakeMetaTool.new
        results = ToolApprovalPolicy.stub(:required_for_call?, true) { run_hooks(tool) }

        assert_equal %w[skip skip], results[@rule.id].map(&:decision)
        assert_equal I18n.t("collavre.workflow.hooks.approval_required", tool: "pr_monitor"), results[@rule.id].first.reason
        assert_empty tool.calls
      end

      test "a rule without body_pattern runs once and recording failures do not raise" do
        set_conditions(@rule, "author_agent" => true)
        save_rule(@rule, @rule.data["workflow_rule"].deep_merge("handler" => { "arguments" => { "pr_url" => "[{{ match }}]" } }))
        tool = FakeMetaTool.new

        results = @task.task_actions.stub(:create!, ->(*) { raise "db down" }) { run_hooks(tool) }

        assert_equal [ "allow" ], results[@rule.id].map(&:decision)
        assert_equal [ { "topic_id" => @topic.id, "pr_url" => "[]" } ], tool.calls.map { |call| call[:arguments] }
      end

      test "without a task the hook still runs but nothing is recorded" do
        tool = FakeMetaTool.new

        results = ::Tools::MetaToolService.stub(:new, ->(*) { tool }) { PostResponseHooks.new(@comment).call }

        assert_equal 2, results[@rule.id].size
        assert_equal 0, TaskAction.where(action_type: PostResponseHooks::ACTION_TYPE).count
        assert_equal "done", HookRun.find_by!(rule_id: @rule.id, comment_id: @comment.id).status
        assert_equal({}, ::Tools::MetaToolService.stub(:new, ->(*) { tool }) { PostResponseHooks.new(@comment).call })
      end

      test "a meta_tool hook is skipped when the tool it runs needs human approval" do
        save_rule(@rule, @rule.data["workflow_rule"].merge("handler" => { "type" => "tool", "name" => "meta_tool",
          "arguments" => { "action" => "run", "tool_name" => "pr_monitor" } }))
        tool = FakeMetaTool.new
        gated = ->(name, agent:) { name == "pr_monitor" && agent == @agent }

        results = ToolApprovalPolicy.stub(:required?, gated) { run_hooks(tool) }

        assert_equal [ "skip" ], results[@rule.id].map(&:decision).uniq
        assert_empty tool.calls
      end

      test "a rule nobody vouched for does not run" do
        @rule.update!(data: @rule.data.except(HookAuthorization::KEY))
        tool = FakeMetaTool.new

        assert_equal({}, run_hooks(tool))
        assert_empty tool.calls
        assert_not HookRun.exists?(rule_id: @rule.id, comment_id: @comment.id)
      end

      test "only an authorized rule evaluates its judge condition" do
        judge = { "questions" => { "has_pr" => { "type" => "choice", "instructions" => "Is a PR linked?",
                                                  "options" => { "YES" => "yes", "NO" => "no" } } },
                  "pass_if" => { "has_pr" => "YES" } }
        set_conditions(@rule, "body_pattern" => PR_PATTERN, "judge" => judge)
        judged = 0
        failing = Struct.new(:pass?).new(false)
        judging = ->(*) { judged += 1; failing }

        Judge.stub(:new, judging) { assert_equal({}, run_hooks(FakeMetaTool.new)) }
        assert_equal 1, judged

        @rule.update!(data: @rule.data.except(HookAuthorization::KEY))
        Judge.stub(:new, judging) { assert_equal({}, run_hooks(FakeMetaTool.new)) }
        assert_equal 1, judged
      end

      test "authorization revoked after the conditions matched skips the claimed run" do
        hooks = PostResponseHooks.new(@comment, task: @task)
        answers = [ true, false ]
        tool = FakeMetaTool.new

        results = hooks.stub(:authorized?, ->(_rule) { answers.shift }) do
          ::Tools::MetaToolService.stub(:new, ->(*) { tool }) { hooks.call }
        end

        assert_equal [ "skip" ], results[@rule.id].map(&:decision)
        assert_equal I18n.t("collavre.workflow.hooks.unauthorized"), results[@rule.id].first.reason
        assert_empty tool.calls
        assert_equal "done", HookRun.find_by!(rule_id: @rule.id, comment_id: @comment.id).status
      end

      test "an edit that bypasses rule settings voids the stamp" do
        @rule.update!(data: @rule.data.deep_merge("workflow_rule" => { "handler" => { "name" => "creative_update_service" } }))
        tool = FakeMetaTool.new

        assert_equal({}, run_hooks(tool))
        assert_empty tool.calls
      end

      test "a shared context admin without admin on the replying creative cannot drive its agent" do
        outsider = users(:two)
        CreativeShare.create!(creative: @container, user: outsider, permission: :admin, shared_by: users(:one))
        vouch(@rule, user: outsider)
        tool = FakeMetaTool.new

        assert_equal({}, run_hooks(tool))
        assert_empty tool.calls
      end

      test "a rule changed after the resolver loaded it does not run" do
        stale = Rule.from(@rule)
        @rule.update!(data: HookAuthorization.stamp(@rule.data.merge("workflow_rule" => @rule.data["workflow_rule"].merge("when" => {})), users(:one)))
        hooks = PostResponseHooks.new(@comment, task: @task)

        assert_not hooks.send(:authorized?, stale)
        assert hooks.send(:authorized?, Rule.from(@rule.reload))
      end

      test "a reply without a creative is never authorized" do
        @comment.stub(:creative, nil) do
          assert_not PostResponseHooks.new(@comment, task: @task).send(:authorized?, Rule.from(@rule))
        end
      end

      test "a claimed pair never runs again, even when its first run never finished" do
        HookRun.create!(rule_id: @rule.id, comment_id: @comment.id)
        tool = FakeMetaTool.new

        assert_equal({}, run_hooks(tool))
        assert_empty tool.calls
      end

      test "the hook context describes the reply" do
        context = PostResponseHooks.new(@comment, task: @task).context

        assert_equal "post_response", context["event_name"]
        assert_equal @comment.id, context.dig("comment", "id")
        assert_equal @topic.id, context.dig("comment", "topic_id")
        assert_equal @topic.id, context.dig("topic", "id")
        assert_equal @agent.name, context.dig("agent", "name")
        assert_equal @task.id, context.dig("task", "id")
        assert_equal "agent_reply", SystemEvents::Envelope.in(context).source
        assert_nil PostResponseHooks.new(@comment).context["task"]
      end

      test "enqueues the hook job only for a persisted, public agent reply" do
        enqueued = []
        human = @target.comments.create!(content: "hi", user: users(:one), topic: @topic)
        private_reply = @target.comments.create!(content: "secret", user: @agent, topic: @topic, private: true)

        WorkflowPostResponseJob.stub(:perform_later, ->(*args) { enqueued << args }) do
          PostResponseHooks.enqueue(@comment, task: @task)
          PostResponseHooks.enqueue(@comment)
          PostResponseHooks.enqueue(nil)
          PostResponseHooks.enqueue(human)
          PostResponseHooks.enqueue(private_reply)
          PostResponseHooks.enqueue(@target.comments.build(content: "unsaved", user: @agent))
        end

        assert_equal [ [ @comment.id, @task.id ], [ @comment.id, nil ] ], enqueued
      end

      test "an enqueue failure never reaches the reply path" do
        WorkflowPostResponseJob.stub(:perform_later, ->(*) { raise "queue down" }) do
          assert_nothing_raised { PostResponseHooks.enqueue(@comment, task: @task) }
        end
      end

      test "the job runs the hooks for an agent reply only" do
        tool = FakeMetaTool.new

        ::Tools::MetaToolService.stub(:new, ->(*) { tool }) do
          WorkflowPostResponseJob.perform_now(@comment.id, @task.id)
          WorkflowPostResponseJob.perform_now(-1)
          human = @target.comments.create!(content: "https://github.com/acme/app/pull/99", user: users(:one), topic: @topic)
          WorkflowPostResponseJob.perform_now(human.id)
        end

        assert_equal 2, tool.calls.size
      end

      private

      def run_hooks(tool)
        ::Tools::MetaToolService.stub(:new, ->(*) { tool }) { PostResponseHooks.new(@comment, task: @task).call }
      end

      def reply(content)
        @target.comments.create!(content: content, user: @agent, topic: @topic, task: @task)
      end

      def set_conditions(rule, conditions)
        save_rule(rule, rule.data["workflow_rule"].merge("when" => conditions))
      end

      # Saves the payload as an admin would through RuleSettings.
      def save_rule(rule, payload, user: users(:one))
        rule.update!(data: HookAuthorization.stamp(rule.data.merge("workflow_rule" => payload), user))
      end

      def vouch(rule, user: users(:one))
        save_rule(rule, rule.data["workflow_rule"], user: user)
      end
    end
  end
end
