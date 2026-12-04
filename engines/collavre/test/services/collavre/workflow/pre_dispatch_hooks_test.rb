# frozen_string_literal: true

require "test_helper"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Workflow
    class PreDispatchHooksTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper

      setup do
        @agent = users(:ai_bot)
        @container = create_rule_container
        @target = create_workflow_creative(description: "Work", data: { "context_ids" => [ @container.id ] })
        @topic = Topic.create!(creative: @target, name: "Turns", user: users(:one))
        @comment = @target.comments.create!(content: "Please deploy to production", user: users(:one),
                                            topic: @topic, skip_dispatch: true)
        @task = Task.create!(name: "Turn", status: "running", agent: @agent, creative: @target, topic_id: @topic.id,
                             trigger_event_name: "comment_created", trigger_event_payload: trigger)
      end

      test "a turn without context rules is allowed and nothing is recorded" do
        lone = create_workflow_creative(description: "No context")

        outcome = hooks(creative: lone).call

        assert_equal PreDispatchOutcome.allow, outcome
        assert_equal 0, actions.count
      end

      test "a block rule renders its reason and stops evaluating later rules" do
        context_rule = rule("context", { "content" => "Agent {{ agent.name }} on task {{ task.id }}" })
        block = rule("block", { "reason" => "No deploys from {{ topic.id }}" })
        later = rule("ask", { "reason" => "never asked" })

        outcome = hooks.call

        assert outcome.block?
        assert_equal [ { rule_id: block.id, reason: "No deploys from #{@topic.id}" } ], outcome.reasons
        assert_equal [ { rule_id: context_rule.id, content: "Agent #{@agent.name} on task #{@task.id}" } ], outcome.contexts
        assert_equal [ context_rule.id, block.id ], outcome.rule_ids
        assert_not_includes actions.map { |action| action.payload["rule_id"] }, later.id

        recorded = action_for(block)
        assert_equal({ "rule_id" => block.id, "comment_id" => @comment.id, "event" => "pre_dispatch", "decision" => "block",
                       "content_digest" => Digest::SHA256.hexdigest(@comment.content) }, recorded.payload)
        assert_equal "done", recorded.status
        assert_equal "allow", action_for(context_rule).payload["decision"]
        assert_nil action_for(context_rule).result["additional_context"]
      end

      test "every matching rule is evaluated in priority order when nothing blocks" do
        first = rule("context", { "content" => "First" })
        skipped = rule("block")
        save(skipped, skipped.data["workflow_rule"].merge("when" => { "body_contains" => [ "never present" ] }))
        ask = rule("ask")
        second = rule("context", { "content" => "Second" })
        create_workflow_rule(parent: @container, event: "comment_created", sequence: 99)

        outcome = hooks.call

        assert outcome.ask?
        assert_empty outcome.reasons
        assert_equal [ "First", "Second" ], outcome.contexts.map { |entry| entry[:content] }
        assert_equal [ first.id, ask.id, second.id ], outcome.rule_ids
      end

      test "a rule whose template fails to render is recorded as an error and skipped" do
        broken = rule("block", { "reason" => "{{ comment.missing_field }}" })

        outcome = hooks.call

        assert_equal "allow", outcome.decision
        assert_empty outcome.rule_ids
        recorded = actions.sole
        assert_equal broken.id, recorded.payload["rule_id"]
        assert_equal "error", recorded.payload["decision"]
        assert_equal "failed", recorded.status
      end

      test "an unvouched rule is never evaluated, not even its judge" do
        judged = rule("block")
        save(judged, judged.data["workflow_rule"].merge("when" => { "judge" => judge_config }))
        judged.update!(data: judged.data.except(HookAuthorization::KEY))

        Judge.stub(:new, ->(*) { flunk "judge must not run" }) do
          assert_equal "allow", hooks.call.decision
        end
        assert_equal 0, actions.count
      end

      test "a rule vouched for by someone without admin on the turn's creative does not run" do
        outsider = users(:two)
        CreativeShare.create!(creative: @container, user: outsider, permission: :admin, shared_by: users(:one))
        rule("block", user: outsider)

        assert_equal "allow", hooks.call.decision
      end

      test "a turn without a creative or a comment still evaluates nothing" do
        rule("block")

        assert_equal "allow", hooks(creative: nil).call.decision
      end

      test "the context describes the turn and falls back to the trigger comment" do
        context = hooks.context

        assert_equal "pre_dispatch", context["event_name"]
        assert_equal @comment.id, context.dig("comment", "id")
        assert_equal @topic.id, context.dig("comment", "topic_id")
        assert_equal @target.id, context.dig("creative", "id")
        assert_equal @topic.id, context.dig("topic", "id")
        assert_equal @agent.name, context.dig("agent", "name")
        assert_equal @task.id, context.dig("task", "id")
        assert_equal "agent_turn", SystemEvents::Envelope.in(context).source

        dispatched = trigger
        Comment.where(id: @comment.id).update_all(content: "Edited after dispatch")
        edited = PreDispatchHooks.new(task: @task, agent: @agent, context: dispatched, creative: @target)
        assert_equal "Please deploy to production", edited.trigger_content, "the rules judge the text that is sent"
        assert_equal Digest::SHA256.hexdigest("Please deploy to production"), edited.content_digest

        @comment.destroy!
        fallback = hooks.context
        assert_equal "Please deploy to production", fallback.dig("comment", "content")
        assert_nil PreDispatchHooks.new(task: @task, agent: @agent, context: nil, creative: nil).context["comment"]
      end

      test "comments coalesced into the turn are judged and digested with the anchor" do
        absorbed = @target.comments.create!(content: "token sk-live-123", user: users(:one), topic: @topic,
                                            skip_dispatch: true)
        block = rule("block", { "reason" => "Secret" })
        save(block, block.data["workflow_rule"].merge("when" => { "body_contains" => [ "sk-live" ] }))
        coalesced = trigger.merge(Orchestration::TaskCoalescer::PAYLOAD_KEY => [ absorbed.id, @comment.id ])

        hooks = PreDispatchHooks.new(task: @task, agent: @agent, context: coalesced, creative: @target)

        assert hooks.call.block?, "a secret in an absorbed comment blocks the turn"
        expected = AiAgent::ClaudeChannelAdapter.trigger_content(coalesced, @agent)
        assert_equal expected, hooks.trigger_content, "the rules judge the text the agent is handed"
        assert_includes hooks.trigger_content, "Please deploy to production"

        digest = hooks.content_digest
        absorbed.update_column(:content, "edited while pending")
        edited = PreDispatchHooks.new(task: @task, agent: @agent, context: coalesced, creative: @target)
        assert_not_equal digest, edited.content_digest, "editing an absorbed comment invalidates an approval"
      end

      test "a routed workflow's source message is judged with the instruction" do
        block = rule("block", { "reason" => "Secret" })
        save(block, block.data["workflow_rule"].merge("when" => { "body_contains" => [ "sk-live" ] }))
        with_source = ->(text, _context, _agent) { "Original: token sk-live-123\n\n#{text}" }

        SourceMessage.stub(:prepend_to, with_source) do
          hooks = self.hooks

          assert hooks.call.block?, "a secret in the routed source message blocks the turn"
          assert_equal AiAgent::ClaudeChannelAdapter.trigger_content(trigger, @agent), hooks.trigger_content
        end
      end

      test "a review turn judges and digests the reviewed message" do
        reviewed = @target.comments.create!(content: "token sk-live-123", user: @agent, topic: @topic,
                                            skip_dispatch: true)
        @comment.update_column(:quoted_comment_id, reviewed.id)
        block = rule("block", { "reason" => "Secret" })
        save(block, block.data["workflow_rule"].merge("when" => { "body_contains" => [ "sk-live" ] }))

        hooks = self.hooks

        assert hooks.call.block?, "a secret in the reviewed message blocks the turn"
        assert_includes hooks.trigger_content, "Original message:\ntoken sk-live-123"
        assert_includes hooks.trigger_content, "Please deploy to production"

        digest = hooks.content_digest
        reviewed.update_column(:content, "edited while pending")
        assert_not_equal digest, self.hooks.content_digest, "editing the reviewed message invalidates an approval"
      end

      test "a failure while resolving rules allows the turn" do
        rule("block")

        Resolver.stub(:new, ->(*) { raise "db down" }) do
          assert_equal PreDispatchOutcome.allow, hooks.call
        end
      end

      test "a failure while recording does not change the decision" do
        rule("block")

        outcome = @task.task_actions.stub(:create!, ->(*) { raise "db down" }) { hooks.call }

        assert outcome.block?
      end

      private

      def hooks(creative: @target)
        PreDispatchHooks.new(task: @task, agent: @agent, context: trigger, creative: creative)
      end

      def trigger
        { "comment" => { "id" => @comment.id, "content" => @comment.content, "user_id" => users(:one).id },
          "creative" => { "id" => @target.id }, "topic" => { "id" => @topic.id } }
      end

      def action_for(rule)
        actions.detect { |action| action.payload["rule_id"] == rule.id } || flunk("no action for rule #{rule.id}")
      end

      def actions
        @task.task_actions.where(action_type: PreDispatchHooks::ACTION_TYPE)
      end

      def rule(type, handler = {}, user: users(:one))
        @sequence = (@sequence || 0) + 1
        created = create_workflow_rule(parent: @container, event: "pre_dispatch", sequence: @sequence,
                                       handler: { "type" => type }.merge(handler))
        save(created, created.data["workflow_rule"], user: user)
        created
      end

      # Saves the payload as an admin would through RuleSettings.
      def save(rule, payload, user: users(:one))
        rule.update!(data: HookAuthorization.stamp(rule.data.merge("workflow_rule" => payload), user))
      end

      def judge_config
        { "questions" => { "risky" => { "type" => "choice", "instructions" => "Risky?",
                                         "options" => { "YES" => "yes", "NO" => "no" } } },
          "pass_if" => { "risky" => "YES" } }
      end
    end
  end
end
