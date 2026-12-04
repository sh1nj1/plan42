# frozen_string_literal: true

require "test_helper"
require_relative "../screening/screening_test_support"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  # pre_dispatch rules run once per turn, before screening, on both the LLM
  # and the Claude Channel path.
  class AiAgentPreDispatchTest < ActiveSupport::TestCase
    include ScreeningTestSupport
    include WorkflowCreativeHelper
    include ActiveJob::TestHelper

    setup do
      @previous_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @owner = users(:one)
      @container = create_rule_container(user: @owner)
      @creative = Creative.create!(description: "Project", user: @owner, data: { "context_ids" => [ @container.id ] })
      @topic = @creative.topics.create!(name: "Shared", user: @owner)
      @agent = create_agent(@owner, name: "Owner Gemini")
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.create!(creative: @creative, user: @agent, permission: :feedback)
      end
      @comment = @creative.comments.create!(topic_id: @topic.id, user: @owner, content: "Drop the database",
                                            skip_dispatch: true)
      @context = { "comment" => { "id" => @comment.id, "content" => @comment.content, "user_id" => @owner.id },
                   "creative" => { "id" => @creative.id }, "topic" => { "id" => @topic.id } }
      @task = Task.create!(name: "Turn", status: "running", agent: @agent, creative: @creative, topic_id: @topic.id,
                           trigger_event_name: "comment_created", trigger_event_payload: @context)
    end

    teardown do
      ActiveJob::Base.queue_adapter = @previous_adapter
    end

    test "a blocked LLM turn is never screened or sent and the sender is told why" do
      enable_screening!
      rule("block", { "reason" => "{{ agent.name }} must not touch databases" })
      screener = fake_screener(0.1)

      built = run_turn(screener, expect: CancelledError)

      assert_nil built
      assert_empty screener.calls
      assert @task.reload.failed?
      notice = @creative.comments.where(user: @agent).last
      assert_equal I18n.t("collavre.workflow.hooks.pre_dispatch_blocked_reason", agent: @agent.display_name,
                          reason: "Owner Gemini must not touch databases"), notice.content
      assert_equal @topic.id, notice.topic_id
    end

    test "a block without a reason posts the generic notice" do
      rule("block")

      run_turn(nil, expect: CancelledError)

      assert_equal I18n.t("collavre.workflow.hooks.pre_dispatch_blocked", agent: @agent.display_name),
                   @creative.comments.where(user: @agent).last.content
    end

    test "an allowed LLM turn keeps the rule context for the turn and is still delivered" do
      rule("context", { "content" => "Reply in haiku" })
      service = AiAgentService.new(@task)

      built = run_turn(nil, service: service)

      assert built
      assert_equal [ "Reply in haiku" ], service.pre_dispatch_contexts.map { |entry| entry[:content] }
      assert_equal "Answer", @task.reload.reply_comment.content
    end

    test "an ask is handed to the ask step" do
      rule("ask", { "reason" => "Check first" })
      service = AiAgentService.new(@task)
      asked = []
      service.define_singleton_method(:apply_pre_dispatch_ask!) { |outcome| asked << outcome }

      assert run_turn(nil, service: service)
      assert_equal [ "ask" ], asked.map(&:decision)
    end

    test "hooks run once per turn and contexts are empty before they ran" do
      service = AiAgentService.new(@task)
      assert_equal [], service.pre_dispatch_contexts
      calls = 0
      outcome = Workflow::PreDispatchOutcome.allow
      fake = Struct.new(:call, :applicable?).new(outcome, false)

      Workflow::PreDispatchHooks.stub(:new, ->(**) { calls += 1; fake }) do
        assert_same outcome, service.run_pre_dispatch_hooks!
        assert_same outcome, service.run_pre_dispatch_hooks!
      end
      assert_equal 1, calls
    end

    test "a snapshot replay or no longer running turn is not judged again" do
      rule("block")
      Workflow::PreDispatchHooks.stub(:new, ->(**) { flunk "hooks must not run" }) do
        @task.update!(pending_tool_call: { "kind" => "approval_gate" })
        assert_nil turn_service.run_pre_dispatch_hooks!

        @task.update!(pending_tool_call: nil, status: "cancelled")
        assert_nil turn_service.run_pre_dispatch_hooks!
      end
    end

    test "a screening resume of the text the rules judged is not judged again" do
      secret_rule
      assert_equal "allow", turn_service.run_pre_dispatch_hooks!.decision
      judged = @task.task_actions.where(action_type: AiAgent::PreDispatch::JUDGED_ACTION_TYPE)
      assert_equal 1, judged.count

      @task.update!(pending_tool_call: { "kind" => Screening::PENDING_KIND })
      hook_actions = @task.task_actions.where(action_type: "workflow_hook").count
      assert_equal "allow", turn_service.run_pre_dispatch_hooks!.decision
      assert_equal 1, judged.count
      assert_equal hook_actions, @task.task_actions.where(action_type: "workflow_hook").count,
                   "unchanged text is not judged again"
      assert_equal Screening::PENDING_KIND, @task.reload.pending_tool_call["kind"], "screening takes its own decision"
    end

    test "a merged comment edited while screening approval is pending is judged before the turn resumes" do
      absorbed = @creative.comments.create!(topic_id: @topic.id, user: users(:two), content: "harmless",
                                            skip_dispatch: true)
      secret_rule
      @task.update!(trigger_event_payload: @context.merge(
        Orchestration::TaskCoalescer::PAYLOAD_KEY => [ absorbed.id, @comment.id ]))
      assert_equal "allow", turn_service.run_pre_dispatch_hooks!.decision

      @task.update!(pending_tool_call: { "kind" => Screening::PENDING_KIND })
      absorbed.update_column(:content, "token sk-live-123")
      assert_raises(CancelledError) { turn_service.run_pre_dispatch_hooks! }

      assert @task.reload.failed?, @task.status
      decisions = @task.task_actions.where(action_type: "workflow_hook").map { |action| action.payload["decision"] }
      assert_equal "block", decisions.last
      assert_includes @creative.comments.where(user: @agent).last.content, "Secret"
    end

    test "a screening resume with no judged record is judged again" do
      rule("block", { "reason" => "Not here" })
      @task.update!(pending_tool_call: { "kind" => Screening::PENDING_KIND })
      assert_raises(CancelledError) { turn_service.run_pre_dispatch_hooks! }
      assert @task.reload.failed?, @task.status
    end

    test "a turn outside any rule container records no judged text" do
      @creative.update!(data: {})
      assert_equal "allow", turn_service.run_pre_dispatch_hooks!.decision
      assert_not @task.task_actions.exists?(action_type: AiAgent::PreDispatch::JUDGED_ACTION_TYPE)
    end

    test "a blocked Claude Channel turn is never delivered" do
      @agent.update_columns(llm_vendor: "anthropic", llm_model: "claude-code")
      AgentSubscription.create!(agent_id: @agent.id, token: SecureRandom.hex(8))
      @task.destroy!
      rule("block", { "reason" => "Not here" })
      assert @agent.reload.claude_channel_agent?
      broadcasts = []

      AgentChannel.stub(:broadcast_to_agent, ->(_id, payload) { broadcasts << payload }) do
        AgentChannel.stub(:broadcast_to_topic, ->(*) { }) do
          ClaudeChannelPresenceJob.stub(:perform_later, nil) do
            AiAgentJob.perform_now(@agent.id, "comment_created", @context)
          end
        end
      end

      assert_empty broadcasts
      task = Task.find_by!(agent: @agent)
      assert task.failed?, task.status
      assert_includes @creative.comments.where(user: @agent).last.content, "Not here"
      assert_equal "block", task.task_actions.find_by!(action_type: "workflow_hook").payload["decision"]
    end

    test "a Claude Channel turn whose merged comment is edited during screening is judged again" do
      enable_screening!
      absorbed = @creative.comments.create!(topic_id: @topic.id, user: users(:two), content: "harmless",
                                            skip_dispatch: true)
      block = rule("block", { "reason" => "Secret" })
      block.update!(data: Workflow::HookAuthorization.stamp(
        block.data.deep_merge("workflow_rule" => { "when" => { "body_contains" => [ "sk-live" ] } }), @owner))
      @task.update!(trigger_event_payload: @context.merge(
        Orchestration::TaskCoalescer::PAYLOAD_KEY => [ absorbed.id, @comment.id ]))
      screener = fake_screener(0.0)
      screener.define_singleton_method(:judge) do |input|
        absorbed.update_column(:content, "token sk-live-123")
        super(input)
      end
      service = AiAgentService.new(@task)

      with_screeners([ screener ]) do
        assert_raises(CancelledError) { service.screen_channel_turn! }
      end

      assert @task.reload.failed?, @task.status
      decisions = @task.task_actions.where(action_type: "workflow_hook").map { |action| action.payload["decision"] }
      assert_equal "block", decisions.last, "the edited text is judged before it can be delivered"
      assert_includes @creative.comments.where(user: @agent).last.content, "Secret"
      assert_nil service.instance_variable_get(:@screened_channel_content)
      assert_equal 1, screener.calls.size, "screening stops at the block"
    end

    test "a Claude Channel turn whose merged comment is edited after the rules judged it is judged before screening" do
      enable_screening!
      absorbed = @creative.comments.create!(topic_id: @topic.id, user: users(:two), content: "harmless",
                                            skip_dispatch: true)
      secret_rule
      @task.update!(trigger_event_payload: @context.merge(
        Orchestration::TaskCoalescer::PAYLOAD_KEY => [ absorbed.id, @comment.id ]))
      screener = fake_screener(0.0)
      service = AiAgentService.new(@task)
      service.define_singleton_method(:run_pre_dispatch_hooks!) do
        super().tap { absorbed.update_column(:content, "token sk-live-123") }
      end

      with_screeners([ screener ]) do
        assert_raises(CancelledError) { service.screen_channel_turn! }
      end

      assert @task.reload.failed?, @task.status
      decisions = @task.task_actions.where(action_type: "workflow_hook").map { |action| action.payload["decision"] }
      assert_equal "block", decisions.last, "the edited text is judged before it is screened"
      assert_nil service.instance_variable_get(:@screened_channel_content)
      assert_empty screener.calls
    end

    test "a Claude Channel turn whose content keeps changing is cancelled" do
      service = turn_service
      service.define_singleton_method(:rejudge_pre_dispatch_hooks!) { Workflow::PreDispatchOutcome.allow }

      assert_raises(CancelledError) { service.screen_channel_turn! }
      assert_equal "cancelled", @task.reload.status
    end

    test "an LLM turn whose merged comment is edited after the rules judged it is judged again" do
      absorbed = @creative.comments.create!(topic_id: @topic.id, user: users(:two), content: "harmless",
                                            skip_dispatch: true)
      secret_rule
      @task.update!(trigger_event_payload: @context.merge(
        Orchestration::TaskCoalescer::PAYLOAD_KEY => [ absorbed.id, @comment.id ]))
      service = AiAgentService.new(@task)
      service.define_singleton_method(:run_pre_dispatch_hooks!) do
        super().tap { absorbed.update_column(:content, "token sk-live-123") }
      end

      built = run_turn(nil, expect: CancelledError, service: service)

      assert_nil built, "the edited text never reaches the agent"
      assert @task.reload.failed?, @task.status
      decisions = @task.task_actions.where(action_type: "workflow_hook").map { |action| action.payload["decision"] }
      assert_equal "block", decisions.last
      assert_includes @creative.comments.where(user: @agent).last.content, "Secret"
    end

    test "an LLM turn renders merged comments from the snapshot the rules judged" do
      absorbed = @creative.comments.create!(topic_id: @topic.id, user: users(:two), content: "harmless",
                                            skip_dispatch: true)
      rule("context", { "content" => "Be careful" })
      @task.update!(trigger_event_payload: @context.merge(
        Orchestration::TaskCoalescer::PAYLOAD_KEY => [ absorbed.id, @comment.id ]))
      service = turn_service
      service.run_pre_dispatch_hooks!
      absorbed.update_column(:content, "edited later")
      service.define_singleton_method(:rejudge_pre_dispatch_hooks!) { nil }

      trigger = service.send(:build_judged_messages)[:messages].find { |message| message[:kind] == :trigger }

      assert_includes trigger[:parts].first[:text], "harmless"
      assert_not_includes trigger[:parts].first[:text], "edited later"
    end

    test "an LLM turn whose hook input keeps changing is cancelled" do
      service = turn_service
      service.run_pre_dispatch_hooks!
      service.define_singleton_method(:rejudge_pre_dispatch_hooks!) { Workflow::PreDispatchOutcome.allow }

      assert_raises(CancelledError) { service.send(:build_judged_messages) }
      assert_equal "cancelled", @task.reload.status
    end

    test "an unchanged hook input is not judged again when the channel trigger is re-read" do
      service = AiAgentService.new(@task)
      service.instance_variable_set(:@creative, @creative)
      service.run_pre_dispatch_hooks!
      Workflow::PreDispatchHooks.stub(:new, ->(**) { Struct.new(:content_digest).new(service.send(:pre_dispatch_hooks).content_digest) }) do
        assert_nil service.send(:rejudge_pre_dispatch_hooks!)
      end
      assert_nil AiAgentService.new(@task).send(:rejudge_pre_dispatch_hooks!), "hooks that never ran are not judged"
    end

    private

    def turn_service
      AiAgentService.new(@task).tap { |service| service.instance_variable_set(:@creative, @creative) }
    end

    def secret_rule
      block = rule("block", { "reason" => "Secret" })
      block.update!(data: Workflow::HookAuthorization.stamp(
        block.data.deep_merge("workflow_rule" => { "when" => { "body_contains" => [ "sk-live" ] } }), @owner))
      block
    end

    def rule(type, handler = {})
      created = create_workflow_rule(parent: @container, event: "pre_dispatch", handler: { "type" => type }.merge(handler))
      created.update!(data: Workflow::HookAuthorization.stamp(created.data, @owner))
      created
    end

    def run_turn(screener, expect: nil, service: AiAgentService.new(@task))
      built = nil
      client = Object.new
      def client.chat(*) = yield("Answer")
      def client.handed_off? = true
      def client.last_handoff_failed? = false
      with_screeners([ screener ].compact) do
        AiClient.stub(:new, ->(**kwargs) { built = kwargs; client }) do
          expect ? assert_raises(expect) { service.call } : service.call
        end
      end
      built
    end
  end
end
