# frozen_string_literal: true

require "test_helper"
require_relative "../screening/screening_test_support"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  # A pre_dispatch `ask` pauses the turn for the agent owner's approval
  # before it is handed over and before screening; the approved turn is still
  # screened.
  class AiAgentPreDispatchApprovalTest < ActiveSupport::TestCase
    include ScreeningTestSupport
    include WorkflowCreativeHelper
    include ActiveJob::TestHelper

    setup do
      @previous_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @admin = users(:one)
      @agent_owner = users(:three)
      @sender = users(:two)
      @container = create_rule_container(user: @admin)
      @creative = Creative.create!(description: "Project", user: @admin, data: { "context_ids" => [ @container.id ] })
      @topic = @creative.topics.create!(name: "Shared", user: @admin)
      @agent = create_agent(@agent_owner, name: "Owner Gemini")
      perform_enqueued_jobs(only: PermissionCacheJob) do
        CreativeShare.create!(creative: @creative, user: @agent, permission: :feedback)
        CreativeShare.create!(creative: @creative, user: @agent_owner, permission: :read)
        CreativeShare.create!(creative: @creative, user: @sender, permission: :feedback)
      end
      @comment = @creative.comments.create!(topic_id: @topic.id, user: @sender, content: "Drop the <b>database</b>",
                                            skip_dispatch: true)
      @context = { "comment" => { "id" => @comment.id, "content" => @comment.content, "user_id" => @sender.id },
                   "creative" => { "id" => @creative.id }, "topic" => { "id" => @topic.id } }
      @task = Task.create!(name: "Turn", status: "running", agent: @agent, creative: @creative, topic_id: @topic.id,
                           trigger_event_name: "comment_created", trigger_event_payload: @context)
    end

    teardown do
      ActiveJob::Base.queue_adapter = @previous_adapter
    end

    test "an ask pauses the turn before screening and asks the agent owner" do
      enable_screening!
      rule("ask", { "reason" => "Touches <i>{{ agent.name }}</i>" })
      screener = fake_screener(0.1)

      assert_nil run_turn(screener, expect: PreDispatchPendingError)

      assert_empty screener.calls, "the ask is decided before screening"
      assert @task.reload.pending_approval?
      pending = @task.pending_tool_call
      assert_equal "pre_dispatch_hook", pending["kind"]
      assert_equal Digest::SHA256.hexdigest(@comment.content), pending["content_digest"]
      assert_equal @agent_owner.id, pending["approver_id"]
      assert_equal @comment.id, pending["comment_id"]
      gate_comment = gate
      assert_equal @agent_owner, gate_comment.approver, "never the sender or the creative owner"
      assert_includes gate_comment.content, "- Touches &lt;i&gt;Owner Gemini&lt;/i&gt;"
      assert_includes gate_comment.content, "<details><summary>Message</summary>"
      assert_includes gate_comment.content, "> Drop the &lt;b&gt;database&lt;/b&gt;"
      assert_includes gate_comment.content, @sender.display_name
      assert_raises(Comments::ApprovalGateDecision::InvalidDecision) do
        Comments::ApprovalGateDecision.new(gate_comment, @sender).call("approved")
      end
    end

    test "an approved turn is not judged again, keeps its rule context and is still screened" do
      enable_screening!
      rule("ask")
      rule("context", { "content" => "Reply in haiku" })
      run_turn(nil, expect: PreDispatchPendingError)
      assert_includes gate.content, I18n.t("collavre.workflow.hooks.pre_dispatch_no_reason")
      approve!("approved")

      service = AiAgentService.new(@task)
      screener = fake_screener(0.1)
      assert run_turn(screener, service: service)

      assert_not_empty screener.calls, "rules can never weaken screening"
      assert_equal [ "Reply in haiku" ], service.pre_dispatch_contexts.map { |entry| entry[:content] }
      assert_equal "Answer", @task.reload.reply_comment.content
      assert_nil @task.pending_tool_call
      assert_equal %w[ask allow owner_approved], hook_decisions
      approved = @task.task_actions.where(action_type: "workflow_hook").last.payload
      assert_equal @agent_owner.id, approved["decided_by"]
      assert_equal "pre_dispatch", approved["event"]
    end

    test "an approved ask is not a screening approval" do
      enable_screening!
      rule("ask")
      run_turn(nil, expect: PreDispatchPendingError)
      approve!("approved")

      assert_nil run_turn(fake_screener(0.6), expect: ScreeningPendingError)
      assert_equal Screening::PENDING_KIND, @task.reload.pending_tool_call["kind"]
      assert_equal 2, @creative.comments.where.not(action: nil).count
    end

    test "an approval of content that changed since is not used and the rules judge again" do
      rule("ask", { "reason" => "Check first" })
      run_turn(nil, expect: PreDispatchPendingError)
      approve!("approved")
      @task.update!(trigger_event_payload: @context.deep_merge("comment" => { "content" => "Drop every table" }))

      run_turn(nil, expect: PreDispatchPendingError)

      assert_equal Digest::SHA256.hexdigest("Drop every table"), @task.reload.pending_tool_call["content_digest"]
      assert_equal %w[ask ask], hook_decisions
    end

    test "an approval covers the text the agent is handed, not a later edit of the comment" do
      rule("ask")
      run_turn(nil, expect: PreDispatchPendingError)
      approve!("approved")
      @comment.update_columns(content: "Drop every table")

      run_turn(nil)

      assert_equal %w[ask owner_approved], hook_decisions
      assert_includes @sent.to_s, "Drop the <b>database</b>"
      assert_not_includes @sent.to_s, "Drop every table"
    end

    test "a denied turn is cancelled and the sender is told" do
      rule("ask")
      run_turn(nil, expect: PreDispatchPendingError)
      approve!("denied")

      assert_nil run_turn(nil, expect: CancelledError)

      assert @task.reload.failed?
      assert_nil @task.reply_comment
      assert_equal I18n.t("collavre.workflow.hooks.pre_dispatch_denied", agent: @agent.display_name),
                   @creative.comments.where(user: @agent, action: nil).last.content
      assert_equal "owner_denied", hook_decisions.last
    end

    test "a decision by someone other than the approver is ignored and the rules judge again" do
      rule("ask")
      run_turn(nil, expect: PreDispatchPendingError)
      pending = @task.reload.pending_tool_call
      @task.update!(status: "running", pending_tool_call: pending.merge(
        "decision" => { "decision" => "approved", "decided_by" => @sender.id }
      ))

      run_turn(nil, expect: PreDispatchPendingError)

      assert_equal %w[ask ask], hook_decisions
    end

    test "an ask is blocked when the agent owner cannot read the creative" do
      outsider = User.create!(email: "outsider-#{SecureRandom.hex(3)}@example.com", name: "Outsider",
                              password: SecureRandom.hex(16))
      @agent.update_columns(created_by_id: outsider.id)
      rule("ask", { "reason" => "Check first" })

      run_turn(nil, expect: CancelledError)

      assert @task.reload.failed?
      assert_includes @creative.comments.where(user: @agent).last.content, "Check first"
    end

    test "an ask pauses a Claude Channel turn until the owner approves it" do
      enable_screening!
      @agent.update_columns(llm_vendor: "anthropic", llm_model: "claude-code")
      AgentSubscription.create!(agent_id: @agent.id, token: SecureRandom.hex(8))
      @task.destroy!
      rule("ask", { "reason" => "Check first" })

      broadcasts = with_screeners([ fake_screener(0.1) ]) { capture_broadcasts { dispatch } }
      assert_empty broadcasts
      task = Task.find_by!(agent: @agent)
      assert task.pending_approval?
      assert_equal "pre_dispatch_hook", task.pending_tool_call["kind"]
      assert_enqueued_with(job: ApprovalGateResumeJob) do
        Comments::ApprovalGateDecision.new(gate, @agent_owner).call("approved")
      end

      screener = fake_screener(0.1)
      broadcasts = with_screeners([ screener ]) { capture_broadcasts { resume(task) } }
      assert_not_empty screener.calls
      assert task.reload.delegated?
      assert_equal [ @comment.content ], broadcasts.map { |data| data.dig(:comment, :content) }.uniq
    end

    test "a denied Claude Channel turn is never delivered" do
      @agent.update_columns(llm_vendor: "anthropic", llm_model: "claude-code")
      AgentSubscription.create!(agent_id: @agent.id, token: SecureRandom.hex(8))
      @task.destroy!
      rule("ask")
      dispatch
      task = Task.find_by!(agent: @agent)
      Comments::ApprovalGateDecision.new(gate, @agent_owner).call("denied")

      broadcasts = capture_broadcasts { resume(task) }

      assert_empty broadcasts
      assert task.reload.failed?
    end

    test "an agent without an owner has no approver and an unknown sender is named as such" do
      hooks = Workflow::PreDispatchHooks.new(task: @task, agent: @agent, context: @context, creative: @creative)
      outcome = Workflow::PreDispatchOutcome.new(decision: "ask", reasons: [ { rule_id: 1, reason: "Check" } ])
      approval = AiAgent::PreDispatchApproval.new(task: @task, agent: @agent, creative: @creative, principal: nil,
                                                  execution_generation: nil)

      error = assert_raises(PreDispatchPendingError) { approval.request!(outcome, hooks) }
      assert_includes error.question, I18n.t("collavre.screening.unknown_sender")
      assert_equal hooks.content_digest, error.content_digest

      @agent.update_columns(created_by_id: nil)
      assert_nil AiAgent::PreDispatchApproval.new(task: @task, agent: @agent.reload, creative: @creative, principal: nil,
                                                  execution_generation: nil).approver
    end

    private

    def rule(type, handler = {})
      created = create_workflow_rule(parent: @container, event: "pre_dispatch", handler: { "type" => type }.merge(handler))
      created.update!(data: Workflow::HookAuthorization.stamp(created.data, @admin))
      created
    end

    def gate
      @creative.comments.where.not(action: nil).last
    end

    def approve!(decision)
      Comments::ApprovalGateDecision.new(gate, @agent_owner).call(decision)
      @task.reload.update!(status: "running")
    end

    def hook_decisions
      @task.task_actions.where(action_type: "workflow_hook").order(:id).map { |action| action.payload["decision"] }
    end

    def run_turn(screener, expect: nil, service: AiAgentService.new(@task))
      built = nil
      client = Object.new
      sent = @sent = []
      client.define_singleton_method(:chat) { |contents, **, &block| sent << contents; block.call("Answer") }
      def client.handed_off? = true
      def client.last_handoff_failed? = false
      with_screeners([ screener ].compact) do
        AiClient.stub(:new, ->(**kwargs) { built = kwargs; client }) do
          expect ? assert_raises(expect) { service.call } : service.call
        end
      end
      built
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
