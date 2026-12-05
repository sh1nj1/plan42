# frozen_string_literal: true

require "test_helper"
require_relative "../screening/screening_test_support"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  # Context that pre_dispatch rules add reaches the agent as part of its turn,
  # is screened with it, and survives an approval resume.
  class AiAgentPreDispatchContextTest < ActiveSupport::TestCase
    include ScreeningTestSupport
    include WorkflowCreativeHelper
    include ActiveJob::TestHelper

    setup do
      @previous_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @owner = users(:one)
      @other = users(:two)
      @container = create_rule_container(user: @owner)
      @creative = Creative.create!(description: "Project", user: @owner, data: { "context_ids" => [ @container.id ] })
      @topic = @creative.topics.create!(name: "Shared", user: @owner)
      @agent = create_agent(@owner, name: "Owner Gemini")
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.create!(creative: @creative, user: @agent, permission: :feedback)
        CreativeShare.create!(creative: @creative, user: @other, permission: :admin)
        CreativeShare.create!(creative: @container, user: @other, permission: :admin)
      end
      @comment = @creative.comments.create!(topic_id: @topic.id, user: @owner, content: "Summarize the plan",
                                            skip_dispatch: true)
      @context = { "comment" => { "id" => @comment.id, "content" => @comment.content, "user_id" => @owner.id },
                   "creative" => { "id" => @creative.id }, "topic" => { "id" => @topic.id } }
      @task = Task.create!(name: "Turn", status: "running", agent: @agent, creative: @creative, topic_id: @topic.id,
                           trigger_event_name: "comment_created", trigger_event_payload: @context)
      enable_screening!
    end

    teardown do
      ActiveJob::Base.queue_adapter = @previous_adapter
    end

    test "an LLM turn carries the rule context as a labelled message that is screened and recorded" do
      rule = context_rule("Answer as {{ agent.name }}")
      screener = fake_screener(0.1)

      sent = run_turn(screener)

      expected = AiAgent::WorkflowContext.text([ { rule_id: rule.id, content: "Answer as Owner Gemini" } ])
      message = sent.find { |entry| entry[:kind] == :workflow_context }
      assert_equal expected, message[:parts].first[:text]
      assert_equal :trigger, sent.last[:kind]
      assert_includes screener.calls.join, "[source: workflow_context]"
      assert_includes screener.calls.join, "Answer as Owner Gemini"
      recorded = @task.task_actions.find_by!(action_type: AiAgent::PreDispatch::CONTEXT_ACTION_TYPE)
      assert_equal [ { "rule_id" => rule.id, "content" => "Answer as Owner Gemini", "author_id" => @owner.id } ],
                   recorded.payload["contexts"]
    end

    test "a turn without rule context records nothing" do
      run_turn(fake_screener(0.1))

      assert_not @task.task_actions.exists?(action_type: AiAgent::PreDispatch::CONTEXT_ACTION_TYPE)
    end

    test "an LLM turn resumed from a screening approval rebuilds the context it was approved with" do
      rule = context_rule("Use the release checklist")
      assert_nil run_turn(fake_screener(0.6), expect: ScreeningPendingError)
      gate = @creative.comments.where.not(action: nil).last
      Comments::ApprovalGateDecision.new(gate, @owner).call("approved")
      @task.reload.update!(status: "running")
      screener = fake_screener(0.99)

      judged = -> { @task.task_actions.where(action_type: Workflow::PreDispatchHooks::ACTION_TYPE).count }
      before = judged.call

      sent = run_turn(screener)

      assert_equal before, judged.call, "a resumed turn of the judged text runs no rules"
      assert_empty screener.calls, "the approval covers the rebuilt turn"
      assert_includes sent.map { |entry| entry[:parts].first[:text] },
                      AiAgent::WorkflowContext.text([ { rule_id: rule.id, content: "Use the release checklist" } ])
      assert_equal "Answer", @task.reload.reply_comment.content
    end

    test "a retried turn whose rule no longer matches supersedes the earlier attempt's context" do
      record_contexts(author_id: @owner.id)

      sent = run_turn(fake_screener(0.1))

      assert_not sent.any? { |entry| entry[:kind] == :workflow_context }
      latest = @task.task_actions.where(action_type: AiAgent::PreDispatch::CONTEXT_ACTION_TYPE).order(:id).last
      assert_equal [], latest.payload["contexts"]
      assert_empty AiAgentService.new(@task).pre_dispatch_contexts, "an approval resume restores no stale context"
    end

    test "rule context counts as foreign unless the owner vouches for every rule" do
      service = AiAgentService.new(@task)
      record_contexts(author_id: @owner.id)
      messages = [ AiAgent::WorkflowContext.message(service.pre_dispatch_contexts) ]
      assert_not service.send(:unverified_creative_context?, messages)
      assert_equal [ @owner ], service.send(:screening_authors, messages)

      service = AiAgentService.new(@task)
      record_contexts(author_id: @owner.id, other_author_id: @other.id)
      assert service.send(:unverified_creative_context?, messages)
      assert_not service.send(:unverified_creative_context?, [])
      assert_includes service.send(:screening_authors, messages), @other

      service = AiAgentService.new(@task)
      record_contexts(author_id: nil)
      assert service.send(:foreign_workflow_context?), "a rule nobody vouches for any longer is foreign"
    end

    test "a Claude Channel turn delivers the screened trigger with the rule context appended" do
      make_claude_channel!
      rule = context_rule("Mind the style guide", author: @other)
      screener = fake_screener(0.1)

      broadcasts = with_screeners([ screener ]) { capture_broadcasts { dispatch } }

      expected = AiAgent::WorkflowContext.append_to(@comment.content,
                                                    [ { rule_id: rule.id, content: "Mind the style guide" } ])
      assert_equal 1, screener.calls.size, "an unchanged trigger is screened once"
      assert_includes screener.calls.first, "Mind the style guide"
      assert_equal [ expected ], broadcasts.map { |data| data.dig(:comment, :content) }.uniq
    end

    test "an owner's Claude Channel turn with the owner's rule is delivered unscreened with its context" do
      make_claude_channel!
      context_rule("Mind the style guide")
      screener = fake_screener(0.99)

      broadcasts = with_screeners([ screener ]) { capture_broadcasts { dispatch } }

      assert_empty screener.calls
      assert_includes broadcasts.first.dig(:comment, :content), "Mind the style guide"
    end

    test "a Claude Channel turn resumed from approval delivers the context it was approved with" do
      make_claude_channel!
      context_rule("Mind the style guide", author: @other)
      with_screeners([ fake_screener(0.6) ]) { capture_broadcasts { dispatch } }
      task = Task.find_by!(agent: @agent)
      gate = @creative.comments.where.not(action: nil).last
      Comments::ApprovalGateDecision.new(gate, @owner).call("approved")
      screener = fake_screener(0.99)

      broadcasts = with_screeners([ screener ]) { capture_broadcasts { resume(task) } }

      assert_empty screener.calls
      assert_includes broadcasts.first.dig(:comment, :content), "Mind the style guide"
    end

    private

    def context_rule(content, author: @owner)
      created = create_workflow_rule(parent: @container, event: "pre_dispatch",
                                     handler: { "type" => "context", "content" => content })
      created.update!(data: Workflow::HookAuthorization.stamp(created.data, author))
      created
    end

    def record_contexts(author_id:, other_author_id: nil)
      contexts = [ { rule_id: 1, content: "One", author_id: author_id } ]
      contexts << { rule_id: 2, content: "Two", author_id: other_author_id } if other_author_id
      @task.task_actions.create!(action_type: AiAgent::PreDispatch::CONTEXT_ACTION_TYPE, status: "done",
                                 payload: { contexts: contexts })
    end

    def run_turn(screener, expect: nil)
      sent = nil
      client = Object.new
      client.define_singleton_method(:chat) { |messages_data, **, &block| sent = messages_data[:messages]; block.call("Answer") }
      def client.handed_off? = true
      def client.last_handoff_failed? = false
      with_screeners([ screener ].compact) do
        AiClient.stub(:new, ->(**) { client }) do
          expect ? assert_raises(expect) { AiAgentService.new(@task).call } : AiAgentService.new(@task).call
        end
      end
      sent
    end

    def make_claude_channel!
      @agent.update_columns(llm_vendor: "anthropic", llm_model: "claude-code")
      AgentSubscription.create!(agent_id: @agent.id, token: SecureRandom.hex(8))
      @task.destroy!
      assert @agent.reload.claude_channel_agent?
    end

    def dispatch
      ClaudeChannelPresenceJob.stub(:perform_later, nil) { AiAgentJob.perform_now(@agent.id, "comment_created", @context) }
    end

    def resume(task)
      ClaudeChannelPresenceJob.stub(:perform_later, nil) do
        Orchestration::TaskResumer.stub(:claude_channel_reachable?, true) do
          ApprovalGateResumeJob.perform_now(task.id, task.reload.pending_tool_call["tool_call_id"])
        end
      end
    end

    def capture_broadcasts
      broadcasts = []
      AgentChannel.stub(:broadcast_to_agent, ->(_id, payload) { broadcasts << payload }) do
        AgentChannel.stub(:broadcast_to_topic, ->(*) { }) { yield }
      end
      broadcasts
    end
  end
end
