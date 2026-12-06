require "test_helper"

class AiAgentJobTest < ActiveJob::TestCase
  setup do
    @owner = users(:one)
    @creative = Creative.create!(user: @owner, description: "Test Creative")
    @comment = Comment.create!(creative: @creative, user: @owner, content: "Hello")

    @agent = User.create!(
      email: "job_test_agent@example.com",
      name: "Job Agent",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-1.5-flash",
      routing_expression: "true",
      endpoint_health_status: :online,
      endpoint_health_checked_at: Time.current,
      searchable: true
    )

    @context = {
      "creative" => { "id" => @creative.id },
      "comment" => { "id" => @comment.id, "content" => "Hello" }
    }
  end

  class FakeAiClient
    def initialize(*args); end
    def chat(contents, tools: [], &block)
      block.call("AI Response") if block
      "AI Response"
    end

    def last_handoff_failed? = false
    def handed_off? = true
  end

  test "creates task and executes service" do
    AiClient.stub :new, FakeAiClient.new do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "test_event", @context)
      end
    end

    # Verify Task creation
    task = Task.last
    assert_equal @agent.id, task.agent.id
    assert_equal "test_event", task.trigger_event_name
    assert_equal "done", task.status

    # Verify Task Actions
    assert_equal 4, task.task_actions.count
    assert_equal [ "start", "prompt_generated", "completion", "reply_created" ], task.task_actions.pluck(:action_type)
    prompt = task.task_actions.find_by!(action_type: "prompt_generated").payload
    assert_equal 0, prompt["history_omitted"]
    assert_equal false, prompt["history_truncated"]

    # Verify final comment is created (not a streaming placeholder)
    reply = @creative.comments.order(:created_at).last
    assert_equal "AI Response", reply.content
    assert_equal @agent.id, reply.user_id
  end

  [ false, true ].each do |queued|
    test "a human mention of signed-out Codex creates a login card after #{queued ? 'queue promotion' : 'immediate dispatch'}" do
      gateway = Collavre::AgentGateway.create!(owner: @owner, name: "Local proxy", base_url: "https://proxy.example.com",
                                              admin_key: "admin", completion_key: "completion", identity_secret: "i" * 32)
      @agent.update!(llm_vendor: "cli_proxy", llm_model: "paperclip/codex_local", agent_gateway: gateway, created_by_id: @owner.id)
      gateway.update!(health_status: :degraded, health_checked_at: Time.current,
                      health_engines: { "mode" => "host", "items" => { "codex" => { "state" => "unauthenticated" } } })
      CreativeShare.create!(creative: @creative, user: @agent, permission: :feedback)
      topic = Topic.create!(name: "Codex sign-in", creative: @creative, user: @owner)
      comment = Comment.create!(creative: @creative, topic: topic, user: @owner, content: "@#{@agent.name}: Hello", skip_dispatch: true)
      if queued
        blocker = Task.create!(name: "Running", status: "running", trigger_event_name: "test_event",
                               agent: @agent, topic_id: topic.id, creative: @creative)
      end

      orchestrator = Collavre::Orchestration::AgentOrchestrator
      workspace = Collavre::AgentWorkspace.resolve!(agent: @agent, user: @owner)
      error = Collavre::CliProxy::EngineUnauthenticatedError.new(engine: "codex", workspace: workspace)
      client = FakeAiClient.new
      client.define_singleton_method(:chat) { |*args, **kwargs| raise error }
      client.define_singleton_method(:handed_off?) { false }

      latest = nil
      AiClient.stub(:new, client) do
        perform_enqueued_jobs(only: AiAgentJob) do
          assert_equal [ @agent ], orchestrator.dispatch("comment_created", comment.dispatch_payload)
          if queued
            assert Task.exists?(topic_id: topic.id, agent: @agent, status: "queued")
            latest = Comment.create!(creative: @creative, topic: topic, user: @owner, content: "One more detail", skip_dispatch: true)
            blocker.update_columns(status: "done")
            orchestrator.dequeue_next_for_topic(topic.id, @creative.id)
          end
        end
      end

      task = Task.find_by!(topic_id: topic.id, agent: @agent, trigger_event_name: "comment_created")
      assert_equal({ "engine" => "codex", "workspace_id" => workspace.id, "retryable" => true },
                   task.trigger_event_payload["engine_login"])
      if queued
        assert_equal latest.id, task.trigger_event_payload.dig("comment", "id")
        assert_includes task.trigger_event_payload["merged_comment_ids"], comment.id
      end
      assert Collavre::CliProxy::InlineLogin.new(task.reply_comment, @owner).manageable?
      assert_includes task.reply_comment.content, "codex"
      assert_not task.reply_comment.private?
    end
  end

  test "skips an agent that went offline after dispatch" do
    @agent.update!(endpoint_health_status: :offline)

    assert_no_difference("Task.count") do
      AiAgentJob.perform_now(@agent.id, "test_event", @context)
    end
  end

  test "a dispatch enqueued before a quota block is suspended for retry" do
    previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    deadline = 1.hour.from_now.change(usec: 0)
    AiAgentJob.perform_later(@agent.id, "test_event", @context)
    @agent.update!(quota_blocked_until: deadline)

    assert_difference("Task.count") do
      perform_enqueued_jobs(only: AiAgentJob)
    end

    task = Task.find_by!(agent: @agent, trigger_event_name: "test_event")
    assert_equal "suspended", task.status
    assert_equal "quota", task.suspend_reason
    assert_equal deadline, task.resume_not_before
  ensure
    ActiveJob::Base.queue_adapter = previous_adapter
  end

  test "cancels a waiting task whose agent went offline" do
    task = Task.create!(
      name: "Waiting task",
      status: "pending",
      agent: @agent,
      creative: @creative,
      trigger_event_name: "test_event",
      trigger_event_payload: @context
    )
    @agent.update!(endpoint_health_status: :offline)

    AiAgentJob.perform_now(task)

    assert_equal "cancelled", task.reload.status
  end

  test "an offline duplicate resumption leaves a running task and its reservation intact" do
    task = Task.create!(
      name: "Approval task",
      status: "pending_approval",
      agent: @agent,
      creative: @creative,
      trigger_event_name: "test_event",
      trigger_event_payload: @context
    )
    running_task = Task.find(task.id)
    assert Collavre::Workflow::TaskAdmission.start!(running_task)
    tracker = Collavre::Orchestration::ResourceTracker.for(@agent)
    assert tracker.reserve!(task.id)
    @agent.update!(endpoint_health_status: :offline)

    orchestrator = Collavre::Orchestration::AgentOrchestrator
    orchestrator.stub :dequeue_next_for_topic, ->(*) { flunk "Duplicate resumption drained the queue" } do
      AiAgentJob.perform_now(task)
    end

    assert_equal "running", task.reload.status
    assert_equal 1, tracker.active_jobs
  ensure
    tracker&.release!(task.id)
  end

  test "does not overwrite a task cancelled after the service returns" do
    task = Task.create!(
      name: "Completion race",
      status: "pending",
      agent: @agent,
      creative: @creative,
      trigger_event_name: "test_event",
      trigger_event_payload: @context
    )
    fake_service = Object.new
    fake_service.define_singleton_method(:call) do
      task.update!(status: "cancelled")
      "Late response"
    end

    AiAgentService.stub :new, ->(_task) { fake_service } do
      AiAgentJob.perform_now(task)
    end

    assert_equal "cancelled", task.reload.status,
                 "the job's done transition must not overwrite an external cancellation"
  end

  test "handles service errors" do
    # Mock AiClient to raise error
    AiClient.stub :new, ->(*args) { raise StandardError, "AI Error" } do
      assert_raises(StandardError) do
        AiAgentJob.perform_now(@agent.id, "test_event", @context)
      end
    end

    task = Task.last
    assert_equal "failed", task.status
  end

  class EmptyAiClient
    def initialize(*args); end
    def chat(contents, tools: [], &block)
      # Do not yield any content
      ""
    end

    def last_handoff_failed? = false
    # An empty answer is an answer: the provider had the payload, as the real
    # client reports for one.
    def handed_off? = true
  end

  test "does not create reply if AI response is empty" do
    AiClient.stub :new, EmptyAiClient.new do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "test_event", @context)
      end
    end

    task = Task.last
    assert_equal "done", task.status

    # Verify Task Actions - reply_created should be missing
    assert_equal 3, task.task_actions.count
    assert_equal [ "start", "prompt_generated", "completion" ], task.task_actions.pluck(:action_type)

    # Verify no new comment created (no placeholder, no reply)
    assert_equal 1, @creative.comments.count # Only the initial comment
    assert_not @creative.comments.exists?(content: Collavre::Comment::STREAMING_PLACEHOLDER_CONTENT)
  end

  class PromptCaptureClient
    attr_reader :captured_system_prompt
    attr_reader :captured_context

    def initialize(vendor:, model:, system_prompt:, llm_api_key:, gateway_url: nil, context: {},
                   before_tool_call: nil, request_timeout_seconds: nil)
      @captured_system_prompt = system_prompt
      @captured_context = context
    end

    def chat(contents, tools: [], &block)
      block.call("AI Response") if block
      "AI Response"
    end

    def last_handoff_failed? = false
    def handed_off? = true
  end

  test "renders system prompt with liquid context" do
    @agent.update!(system_prompt: "You are helpful for {{ creative.description }}")

    capture_client = nil

    AiClient.stub :new, ->(**kwargs) { capture_client = PromptCaptureClient.new(**kwargs) } do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "test_event", @context)
      end
    end

    assert_equal "You are helpful for Test Creative", capture_client.captured_system_prompt
  end

  class MessageCaptureClient
    attr_reader :captured_messages_data

    def initialize(*args); end

    def chat(messages_data, tools: [], &block)
      @captured_messages_data = messages_data
      block.call("AI Response") if block
      "AI Response"
    end

    def last_handoff_failed? = false
    def handed_off? = true

    # Extract the messages array from the Hash (or return as-is for backward compat)
    def captured_messages
      @captured_messages_data.is_a?(Hash) ? @captured_messages_data[:messages] : @captured_messages_data
    end
  end

  test "includes chat history in messages" do
    # Create some history
    # 1. User comment
    Comment.create!(creative: @creative, user: @owner, content: "Previous user message", created_at: 10.minutes.ago)
    # 2. Agent comment (simulated)
    Comment.create!(creative: @creative, user: @agent, content: "Previous agent message", created_at: 5.minutes.ago)

    capture_client = nil

    AiClient.stub :new, ->(**kwargs) { capture_client = MessageCaptureClient.new(**kwargs) } do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "test_event", @context)
      end
    end

    messages = capture_client.captured_messages

    # Expected messages:
    # 1. Creative context (system/user)
    # 2. Previous user message
    # 3. Previous agent message
    # 4. Current trigger message

    # Note: The exact index depends on implementation details (e.g. creative context might be first)
    # Let's check for existence and order

    user_msg_idx = messages.index { |m| m[:role] == "user" && m[:parts][0][:text].include?("Previous user message") }
    agent_msg_idx = messages.index { |m| m[:role] == "model" && m[:parts][0][:text].include?("Previous agent message") }
    current_msg_idx = messages.index { |m| m[:role] == "user" && m[:parts][0][:text].include?("Hello") }

    assert user_msg_idx, "Previous user message not found"
    assert agent_msg_idx, "Previous agent message not found"
    assert current_msg_idx, "Current message not found"

    assert user_msg_idx < agent_msg_idx
    assert agent_msg_idx < current_msg_idx
  end

  test "skips execution when task is already cancelled before job runs" do
    task = Task.create!(
      name: "Response to test_event",
      status: "running",
      trigger_event_name: "test_event",
      trigger_event_payload: @context,
      agent: @agent
    )

    # Pre-cancel the task to simulate comment deletion before job starts
    task.update!(status: "cancelled")

    AiClient.stub :new, FakeAiClient.new do
      AiAgentJob.perform_now(task)
    end

    # Task should remain cancelled — job should not have run
    assert_equal "cancelled", task.reload.status
    assert_equal 0, task.task_actions.count
  end

  test "cancels during streaming when task status changes to cancelled" do
    task = Task.create!(
      name: "Response to test_event",
      status: "pending",
      trigger_event_name: "test_event",
      trigger_event_payload: @context,
      agent: @agent
    )

    # Client that cancels the task mid-stream to simulate user deleting message
    cancelling_client = Class.new do
      define_method(:initialize) { |*args, **kwargs| }
      define_method(:chat) do |contents, tools: [], &block|
        block.call("chunk 0 ") if block
        # Simulate user deleting their comment → task gets cancelled
        task.update!(status: "cancelled")
        block.call("chunk 1 ") if block
        "chunk 0 chunk 1 "
      end
      define_method(:last_handoff_failed?) { false }
      # Streamed before the stop, as the real client records.
      define_method(:handed_off?) { true }
    end

    # Temporarily set cancel check interval to 0 so it checks on every chunk
    lifecycle_klass = Collavre::AiAgent::AgentLifecycleManager
    original_interval = lifecycle_klass::CANCEL_CHECK_INTERVAL
    lifecycle_klass.send(:remove_const, :CANCEL_CHECK_INTERVAL)
    lifecycle_klass.const_set(:CANCEL_CHECK_INTERVAL, 0)

    AiClient.stub :new, cancelling_client.new do
      AiAgentJob.perform_now(task)
    end

    assert_equal "cancelled", task.reload.status
    assert_includes task.task_actions.pluck(:action_type), "cancelled"
  ensure
    lifecycle_klass = Collavre::AiAgent::AgentLifecycleManager
    lifecycle_klass.send(:remove_const, :CANCEL_CHECK_INTERVAL)
    lifecycle_klass.const_set(:CANCEL_CHECK_INTERVAL, original_interval)
  end

  # A turn stopped mid-answer settles here, in this rescue, and not where it was
  # stopped: the user's Stop is committed from a web request while this worker is
  # still inside the provider call, so Task's status callback is asked a poll
  # interval before AiAgentService's ensure records whether the payload got
  # there. These two drive the real ordering through the real job.
  test "a dispatch dropped against a turn stopped after the handoff is not restored" do
    topic, _swallowed, task = stopped_turn_fixture

    with_zero_cancel_interval do
      AiClient.stub :new, stopping_client(task, handed_off: true).new do
        AiAgentJob.perform_now(task)
      end
    end

    assert_equal "cancelled", task.reload.status, "premise: the user's Stop landed"
    assert_empty dispatches_besides(task, topic),
                 "the provider had that comment; re-dispatching it answers it twice"
  end

  # The mirror, and what keeps the settling from becoming "cancelled restores
  # nothing": stopped before anything reached the provider, the comments this
  # turn silenced are owed back.
  test "a dispatch dropped against a turn stopped before the handoff is restored when it settles" do
    topic, swallowed, task = stopped_turn_fixture

    with_zero_cancel_interval do
      AiClient.stub :new, stopping_client(task, handed_off: false).new do
        AiAgentJob.perform_now(task)
      end
    end

    assert_equal "cancelled", task.reload.status, "premise: the user's Stop landed"
    assert_equal [ swallowed.id ],
                 dispatches_besides(task, topic).map { |t| t.trigger_event_payload.dig("comment", "id") },
                 "nothing read that comment; it has no turn unless this one gives it back"
  end

  test "quota error losing to cancellation restores a pre-handoff dropped dispatch" do
    topic, swallowed, task = stopped_turn_fixture
    client = Class.new do
      define_method(:chat) do |*, **|
        Collavre::Task.find(task.id).update!(status: "cancelled")
        raise Collavre::Quota::ExceededError
      end
      define_method(:last_handoff_failed?) { true }
      define_method(:handed_off?) { false }
    end.new

    with_test_queue do
      AiClient.stub :new, client do
        AiAgentJob.perform_now(task)
      end
      restored = enqueued_jobs.select { |job| job[:job] == Collavre::AiAgentJob }
      assert_equal [ swallowed.id ], restored.map { |job| job[:args][2].dig("comment", "id") }
      assert_equal "cancelled", task.reload.status
      assert_equal 0, @agent.reload.quota_retry_count
      assert_nil @agent.quota_blocked_until
      assert_empty enqueued_jobs.select { |job| job[:job] == Collavre::ResumeSuspendedTasksJob }
    end
  end

  # StuckDetector can fail the row while this job is still inside #chat. The
  # status callback must wait, but the live worker must not leave the dispatch
  # waiting for the periodic sweep once it does come out and can answer whether
  # a handoff happened.
  test "a worker settles and restores a stuck failure when its provider call exits" do
    topic, swallowed, task = stopped_turn_fixture
    with_test_queue do
      assert_enqueued_jobs 0

      probe = -> {
        assert_enqueued_jobs 0,
                             "stuck recovery ran while the provider call was still active"
      }
      client = failing_after_stuck_recovery_client(task, probe)

      Collavre::Orchestration::AgentOrchestrator.stub(:dequeue_next_for_topic, ->(*) { }) do
        AiClient.stub :new, client.new do
          assert_raises(StandardError) { AiAgentJob.perform_now(task) }
        end
      end

      restored = enqueued_jobs.select { |job| job[:job] == Collavre::AiAgentJob }
      assert_equal 1, restored.size
      assert_equal swallowed.id, restored.sole[:args][2].dig("comment", "id"),
                   "the failed provider call handed nothing over, so its worker owes the dispatch back"
      assert_equal "failed", task.reload.status
      assert_not Collavre::Orchestration::DeliveryRecord.worker_settling?(
        task.trigger_event_payload
      ), "the live worker settled the marker rather than leaving the sweep to guess"
      assert_equal topic.id, task.topic_id
    end
  end

  # A running turn with one dispatch dropped against it, and the comment that
  # dispatch was for.
  def stopped_turn_fixture
    topic = Topic.create!(name: "Stop topic", creative: @creative, user: @owner)
    share = Collavre::CreativeShare.find_or_create_by!(creative: @creative, user: @agent)
    share.update!(permission: "feedback")
    Collavre::CreativeSharesCache.find_or_create_by!(
      creative_id: @creative.id, user_id: @agent.id, permission: :feedback
    )
    swallowed = Comment.create!(
      creative: @creative, user: @owner, topic: topic,
      content: "@#{@agent.name}: swallowed", skip_dispatch: true
    )
    task = Task.create!(
      name: "Turn", status: "running", trigger_event_name: "comment_created",
      trigger_event_payload: @context.merge(
        "topic" => { "id" => topic.id },
        "sender" => { "id" => @owner.id, "name" => @owner.name }
      ),
      agent: @agent, topic_id: topic.id, creative_id: @creative.id
    )
    assert Collavre::Orchestration::DeliveryRecord.claim_drop!(task, swallowed.id),
           "premise: a dispatch was dropped against this turn"
    # The job starts only a turn still waiting to start (TaskAdmission.start!).
    task.update_column(:status, "pending")
    [ topic, swallowed, task.reload ]
  end

  # Streams, then has somebody else press Stop — a separately loaded row, as the
  # controller has: the object this worker holds is not the one that is written.
  def stopping_client(task, handed_off:)
    Class.new do
      define_method(:initialize) { |*args, **kwargs| }
      define_method(:chat) do |contents, tools: [], &block|
        block.call("partial ") if block && handed_off
        Collavre::Task.find(task.id).update!(status: "cancelled")
        block.call("more") if block
        "partial more"
      end
      define_method(:last_handoff_failed?) { false }
      define_method(:handed_off?) { handed_off }
    end
  end

  def failing_after_stuck_recovery_client(task, probe)
    Class.new do
      define_method(:initialize) { |*args, **kwargs| }
      define_method(:chat) do |contents, tools: [], &block|
        item = Collavre::Orchestration::StuckDetector::StuckItem.new(
          type: :task, item: task.reload, reason: :no_progress,
          stuck_since: 1.hour.ago, escalation_targets: []
        )
        Collavre::Orchestration::StuckDetector.new.send(:recover_stuck_task, item)
        probe.call
        raise StandardError, "provider call ended without a handoff"
      end
      define_method(:last_handoff_failed?) { false }
      define_method(:handed_off?) { false }
    end
  end

  def with_test_queue
    original = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    clear_enqueued_jobs
    yield
  ensure
    clear_enqueued_jobs
    ActiveJob::Base.queue_adapter = original
  end

  def dispatches_besides(task, topic)
    Task.where(agent: @agent, topic_id: topic.id).where.not(id: task.id)
  end

  def with_zero_cancel_interval
    klass = Collavre::AiAgent::AgentLifecycleManager
    original = klass::CANCEL_CHECK_INTERVAL
    klass.send(:remove_const, :CANCEL_CHECK_INTERVAL)
    klass.const_set(:CANCEL_CHECK_INTERVAL, 0)
    yield
  ensure
    klass.send(:remove_const, :CANCEL_CHECK_INTERVAL)
    klass.const_set(:CANCEL_CHECK_INTERVAL, original)
  end

  test "triggers dequeue_next_for_topic on completion" do
    topic = Topic.create!(name: "Test Topic", creative: @creative, user: @owner)
    context_with_topic = @context.merge("topic" => { "id" => topic.id })

    # Create a queued task waiting in line
    queued_task = Task.create!(
      name: "Queued task", status: "queued",
      trigger_event_name: "comment_created",
      trigger_event_payload: context_with_topic,
      agent: @agent, topic_id: topic.id,
      creative_id: @creative.id
    )

    AiClient.stub :new, FakeAiClient.new do
      AiAgentJob.perform_now(@agent.id, "test_event", context_with_topic)
    end

    # The completed task should have triggered dequeue — queued task is no longer queued
    # (inline adapter runs it immediately so it progresses past "pending")
    assert_not_equal "queued", queued_task.reload.status
  end

  test "triggers dequeue_next_for_topic on failure" do
    topic = Topic.create!(name: "Test Topic", creative: @creative, user: @owner)
    context_with_topic = @context.merge("topic" => { "id" => topic.id })

    queued_task = Task.create!(
      name: "Queued task", status: "queued",
      trigger_event_name: "comment_created",
      trigger_event_payload: context_with_topic,
      agent: @agent, topic_id: topic.id,
      creative_id: @creative.id
    )

    AiClient.stub :new, ->(*args) { raise StandardError, "AI Error" } do
      assert_raises(StandardError) do
        AiAgentJob.perform_now(@agent.id, "test_event", context_with_topic)
      end
    end

    # Dequeue should have been triggered despite failure
    assert_not_equal "queued", queued_task.reload.status
  end

  test "fetches latest comments when history exceeds limit" do
    # Create 60 comments
    60.times do |i|
      Comment.create!(creative: @creative, user: @owner, content: "Message #{i}", created_at: (60 - i).minutes.ago)
    end

    capture_client = nil

    AiClient.stub :new, ->(**kwargs) { capture_client = MessageCaptureClient.new(**kwargs) } do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "test_event", @context)
      end
    end

    messages = capture_client.captured_messages
    message_texts = messages.map { |m| m[:parts][0][:text] }

    # Should include "Message 59" (most recent, with speaker label)
    assert message_texts.any? { |t| t.include?("Message 59") }, "Expected message_texts to include 'Message 59'"

    # Should NOT include "Message 0" (oldest)
    assert_not message_texts.any? { |t| t.include?("Message 0") }, "Expected message_texts NOT to include 'Message 0'"

    # Verify we have roughly 50 history items + creative context + trigger payload
    # Exact count depends on implementation details, but should be around 52-53
    assert messages.count > 40
    assert messages.count < 60
  end

  test "skips duplicate execution when agent already has running task for same comment" do
    # Create an existing running task for the same agent + comment
    Task.create!(
      name: "Response to comment_created",
      status: "running",
      trigger_event_name: "comment_created",
      trigger_event_payload: @context,
      agent: @agent,
      topic_id: nil
    )

    initial_task_count = Task.where(agent_id: @agent.id).count

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "comment_created", @context)
      end
    end

    # No new task should have been created
    assert_equal initial_task_count, Task.where(agent_id: @agent.id).count,
      "Expected no new task when duplicate running task exists for same comment"
  end

  test "delayed job skips dispatch when the topic was assigned to another agent during the delay" do
    # Scheduler returns :delayed for a busy / rate-limited agent and enqueues
    # with agent.id — no Task row exists yet, so there is nothing to cancel when
    # the assignment lands. Nothing re-matches before execution either, so
    # without a check here a demoted agent speaks in a topic that is now
    # exclusively someone else's.
    topic = Topic.create!(creative: @creative, name: "assigned-during-delay", user: @owner)
    primary = User.create!(
      email: "assigned_primary@example.com", name: "Assigned Primary",
      password: "password", llm_vendor: "google", llm_model: "gemini-1.5-flash",
      searchable: true
    )
    topic.set_primary_agent!(primary)

    context = @context.merge("topic" => { "id" => topic.id })
    tasks_before = Task.where(agent_id: @agent.id).count

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      AiAgentJob.perform_now(@agent.id, "comment_created", context)
    end

    assert_equal tasks_before, Task.where(agent_id: @agent.id).count,
      "an agent the topic assignment now excludes must not run"
  end

  test "delayed job still dispatches when the assignment names this agent" do
    topic = Topic.create!(creative: @creative, name: "assigned-to-me", user: @owner)
    topic.set_primary_agent!(@agent)

    context = @context.merge("topic" => { "id" => topic.id })
    tasks_before = Task.where(agent_id: @agent.id).count

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      AiAgentJob.perform_now(@agent.id, "comment_created", context)
    end

    assert_equal tasks_before + 1, Task.where(agent_id: @agent.id).count,
      "the assigned primary agent must still run"
  end

  test "skips duplicate execution when agent has delegated Claude Channel task for same comment" do
    # A delegated task is still in-flight (waiting on external MCP reply);
    # re-dispatching the same comment would produce duplicate replies.
    Task.create!(
      name: "Response to comment_created",
      status: "delegated",
      trigger_event_name: "comment_created",
      trigger_event_payload: @context,
      agent: @agent,
      topic_id: nil
    )

    initial_task_count = Task.where(agent_id: @agent.id).count

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "comment_created", @context)
      end
    end

    assert_equal initial_task_count, Task.where(agent_id: @agent.id).count,
      "Expected no new task when duplicate delegated task exists for same comment"
  end

  test "releases resources in ensure block on success" do
    AiClient.stub :new, FakeAiClient.new do
      AiAgentJob.perform_now(@agent.id, "test_event", @context)
    end

    tracker = Collavre::Orchestration::ResourceTracker.for(@agent)
    assert_equal 0, tracker.active_jobs,
      "Expected active_jobs to be 0 after successful completion"
  end

  test "releases resources in ensure block on error" do
    AiClient.stub :new, ->(*args) { raise StandardError, "AI Error" } do
      assert_raises(StandardError) do
        AiAgentJob.perform_now(@agent.id, "test_event", @context)
      end
    end

    tracker = Collavre::Orchestration::ResourceTracker.for(@agent)
    assert_equal 0, tracker.active_jobs,
      "Expected active_jobs to be 0 after error"
  end

  test "a turn suspended inside the service is left suspended, not failed" do
    captured_task = nil
    fake_service = Object.new
    fake_service.define_singleton_method(:call) do
      Collavre::Orchestration::TaskResumer.suspend!(captured_task, reason: :quota)
      raise Collavre::TaskSuspendedError
    end

    Collavre::AiAgentService.stub :new, ->(task) { captured_task = task; fake_service } do
      assert_nothing_raised { AiAgentJob.perform_now(@agent.id, "test_event", @context) }
    end

    assert_equal "suspended", captured_task.reload.status
    assert_equal "quota", captured_task.suspend_reason
    assert_equal 0, Collavre::Orchestration::ResourceTracker.for(@agent).active_jobs
  end

  test "an interrupted attempt that returns after its turn was resumed leaves the new attempt alone" do
    tracker = Collavre::Orchestration::ResourceTracker.for(@agent)
    captured_task = nil
    new_generation = nil
    fake_service = Object.new
    fake_service.define_singleton_method(:call) do
      # Suspended, resumed and started again by another worker while this
      # attempt's provider call was still out.
      Collavre::Orchestration::TaskResumer.suspend!(captured_task, reason: :server_restart)
      Collavre::Orchestration::TaskResumer.resume!(captured_task)
      captured_task.reload.update!(status: "pending") unless captured_task.status == "pending"
      Collavre::Workflow::TaskAdmission.start!(captured_task, execution_job_id: "resumed-job")
      tracker.reserve!(captured_task.id)
      new_generation = Collavre::Orchestration::ExecutionFence.generation(captured_task.reload)
      "late answer"
    end

    Collavre::AiAgentService.stub :new, ->(task) { captured_task = task; fake_service } do
      assert_nothing_raised { AiAgentJob.perform_now(@agent.id, "test_event", @context) }
    end

    captured_task.reload
    assert_equal "running", captured_task.status, "the old attempt must not finish the new one"
    assert_equal new_generation, Collavre::Orchestration::ExecutionFence.generation(captured_task)
    assert_equal 1, tracker.active_jobs, "the new attempt keeps its reservation"
  end

  test "does not release resources on approval pending" do
    # Stub AiAgentService to raise ApprovalPendingError directly
    fake_service = Minitest::Mock.new
    fake_service.expect(:call, nil) { raise Collavre::ApprovalPendingError }

    Collavre::AiAgentService.stub :new, ->(_task) { fake_service } do
      AiAgentJob.perform_now(@agent.id, "test_event", @context)
    end

    tracker = Collavre::Orchestration::ResourceTracker.for(@agent)
    assert_operator tracker.active_jobs, :>, 0,
      "Expected active_jobs > 0 when approval is pending"
  end

  test "approval-pending slot is keyed by task.id so external cancel can release it" do
    # The job exits via ApprovalPendingError holding the slot, then later runs
    # (resume / cancel / stuck recovery) all release! by task.id. The held slot
    # must therefore be keyed by the stable task.id, not the per-run job_id, or
    # those releases no-op and the slot leaks until the cache expiry.
    captured_task = nil
    fake_service = Minitest::Mock.new
    fake_service.expect(:call, nil) { raise Collavre::ApprovalPendingError }

    Collavre::AiAgentService.stub :new, ->(task) { captured_task = task; fake_service } do
      AiAgentJob.perform_now(@agent.id, "test_event", @context)
    end

    tracker = Collavre::Orchestration::ResourceTracker.for(@agent)
    assert_operator tracker.active_jobs, :>, 0, "Expected the slot to be held while approval is pending"

    tracker.release!(captured_task.id)
    assert_equal 0, tracker.active_jobs,
      "Expected release!(task.id) to free the approval-pending slot"
  end

  test "allows execution when existing task for same comment is done" do
    # Create a completed task for the same agent + comment
    Task.create!(
      name: "Response to comment_created",
      status: "done",
      trigger_event_name: "comment_created",
      trigger_event_payload: @context,
      agent: @agent,
      topic_id: nil
    )

    initial_task_count = Task.where(agent_id: @agent.id).count

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      perform_enqueued_jobs do
        AiAgentJob.perform_later(@agent.id, "comment_created", @context)
      end
    end

    # A new task should have been created (the done one doesn't block)
    assert_operator Task.where(agent_id: @agent.id).count, :>, initial_task_count,
      "Expected new task when existing task is done"
  end

  test "claude channel dispatch without a topic fails the task" do
    claude_agent = User.create!(
      email: "cc-topicless-agent@agent.collavre.local",
      name: "Claude Topicless Agent",
      password: SecureRandom.hex(32),
      llm_vendor: "anthropic",
      llm_model: "claude-code",
      created_by_id: @owner.id,
      searchable: false
    )
    Collavre::AgentSubscription.create!(agent_id: claude_agent.id, token: SecureRandom.hex(8))

    # A Claude Channel agent has nowhere to broadcast a dispatch that carries no
    # topic, so ClaudeChannelAdapter raises and the job's rescue must mark the
    # task failed rather than leave it running and holding the agent slot.
    topicless_context = {
      "creative" => { "id" => @creative.id },
      "comment" => { "id" => @comment.id, "content" => "Run without a topic" }
    }

    task = Task.create!(
      name: "Claude topicless task",
      status: "pending",
      agent: claude_agent,
      creative_id: @creative.id,
      trigger_event_payload: topicless_context
    )

    assert_raises(Collavre::AiAgent::ClaudeChannelAdapter::UndeliverableError) do
      AiAgentJob.perform_now(task)
    end

    assert_equal "failed", task.reload.status
  end

  test "claude channel task is delegated before adapter deliver" do
    claude_agent = User.create!(
      email: "cc-race-agent@agent.collavre.local",
      name: "Claude Race Agent",
      password: SecureRandom.hex(32),
      llm_vendor: "anthropic",
      llm_model: "claude-code",
      created_by_id: @owner.id,
      searchable: false
    )
    Collavre::AgentSubscription.create!(agent_id: claude_agent.id, token: SecureRandom.hex(8))

    topic = Topic.create!(creative: @creative, name: "cc-race", user: @owner)
    context = {
      "creative" => { "id" => @creative.id },
      "topic" => { "id" => topic.id },
      "comment" => { "id" => @comment.id, "content" => "Race test" }
    }

    status_at_deliver = nil
    payload_at_deliver = nil
    delivered = false
    fake_adapter = Class.new do
      define_method(:initialize) { |agent:, context:, task: nil, content: nil| @agent = agent }
      define_method(:deliver) do
        row = Task.where(agent_id: @agent.id).order(:created_at).last
        status_at_deliver = row&.status
        payload_at_deliver = row&.trigger_event_payload
        delivered = true
        nil
      end
    end

    Collavre::ClaudeChannelPresenceJob.stub :perform_later, nil do
      Collavre::AiAgent::ClaudeChannelAdapter.stub :new, ->(**kw) { fake_adapter.new(**kw) } do
        AiAgentJob.perform_now(claude_agent.id, "comment_created", context)
      end
    end

    assert delivered, "Expected ClaudeChannelAdapter#deliver to be invoked"
    assert_equal "delegated", status_at_deliver,
      "Task must be in 'delegated' state before the MCP dispatch so a fast reply can find it"

    fence = Collavre::Orchestration::ExecutionFence
    assert_equal({ "generation" => payload_at_deliver[fence::GENERATION_KEY], "state" => "pending" },
                 payload_at_deliver[fence::HANDOFF_KEY],
                 "the handoff marker must be written with the delegated status, before the broadcast")

    task = Task.where(agent_id: claude_agent.id).last
    assert_equal "delegated", task.status
  end

  test "claude channel job skips dispatch when task cancelled between reserve and delegated" do
    # Simulates AgentsController#destroy cancelling a running Claude Channel
    # task while AiAgentJob#perform is between tracker.reserve! and the
    # running → delegated transition. The atomic `WHERE status = 'running'`
    # UPDATE finds no rows to flip when status has already moved to
    # "cancelled", so the job skips dispatch instead of overwriting the
    # external cancel and broadcasting to a clientless stream.
    claude_agent = User.create!(
      email: "cc-cancel-race-agent@agent.collavre.local",
      name: "Claude Cancel Race Agent",
      password: SecureRandom.hex(32),
      llm_vendor: "anthropic",
      llm_model: "claude-code",
      created_by_id: @owner.id,
      searchable: false
    )

    topic = Topic.create!(creative: @creative, name: "cc-cancel-race", user: @owner)
    # Online, so the job gets past the offline guard to the reserve! race.
    Collavre::AgentSubscription.create!(agent_id: claude_agent.id, token: "cc-cancel-race")
    task = Collavre::Task.create!(
      name: "Pre-existing running task",
      status: "pending",
      trigger_event_name: "comment_created",
      agent: claude_agent,
      topic_id: topic.id,
      creative_id: @creative.id
    )

    # Fake tracker that simulates AgentsController#destroy landing between
    # tracker.reserve! and the running → delegated transition by flipping
    # the task to "cancelled" inside reserve!.
    fake_tracker = Object.new
    fake_tracker.define_singleton_method(:reserve!) do |_resource_id, **_opts|
      task.update!(status: "cancelled")
      true
    end
    fake_tracker.define_singleton_method(:release!) { |_resource_id, **_opts| true }

    delivered = false
    fake_adapter = Class.new do
      define_method(:initialize) { |agent:, context:, task: nil, content: nil| }
      define_method(:deliver) { delivered = true; nil }
    end

    Collavre::Orchestration::ResourceTracker.stub :for, ->(_agent) { fake_tracker } do
      Collavre::AiAgent::ClaudeChannelAdapter.stub :new, ->(**kw) { fake_adapter.new(**kw) } do
        AiAgentJob.perform_now(task)
      end
    end

    assert_equal "cancelled", task.reload.status,
      "task must stay cancelled — job must not overwrite with 'delegated'"
    refute delivered, "ClaudeChannelAdapter#deliver must not run after external cancel"
  end

  test "claude channel delayed job skips dispatch when session unregistered during delay" do
    # Simulates Scheduler returning :delayed for a busy / rate-limited Claude
    # Channel agent. Scheduler enqueues AiAgentJob with agent.id (no Task row
    # yet). During the delay, the MCP session unregisters and
    # AgentsController#destroy / AgentChannel#unsubscribed clears
    # routing_expression. When the delayed job fires, the agent_id-keyed path
    # must NOT create a Task, flip it to "delegated", or invoke the adapter —
    # there is no live client to receive the broadcast.
    claude_agent = User.create!(
      email: "cc-delayed-offline-agent@agent.collavre.local",
      name: "Claude Delayed Offline Agent",
      password: SecureRandom.hex(32),
      llm_vendor: "anthropic",
      llm_model: "claude-code",
      routing_expression: nil,
      created_by_id: @owner.id,
      searchable: false
    )

    topic = Topic.create!(creative: @creative, name: "cc-delayed-offline", user: @owner)
    context = {
      "creative" => { "id" => @creative.id },
      "topic" => { "id" => topic.id },
      "comment" => { "id" => @comment.id, "content" => "Delayed test" }
    }

    delivered = false
    fake_adapter = Class.new do
      define_method(:initialize) { |agent:, context:, task: nil, content: nil| }
      define_method(:deliver) { delivered = true; nil }
    end

    tasks_before = Task.where(agent_id: claude_agent.id).count

    Collavre::AiAgent::ClaudeChannelAdapter.stub :new, ->(**kw) { fake_adapter.new(**kw) } do
      AiAgentJob.perform_now(claude_agent.id, "comment_created", context)
    end

    refute delivered,
      "ClaudeChannelAdapter#deliver must not run for an unregistered Claude Channel session"
    assert_equal tasks_before, Task.where(agent_id: claude_agent.id).count,
      "no Task row should be created for an offline Claude Channel session"
  end

  test "claude channel queued task skips dispatch when session went offline before dequeue" do
    # Topic-concurrency queueing path: Scheduler returns :queued, a Task row
    # is created and held in queued state. Later, dequeue_next_for_topic
    # (after another task completes or stuck recovery drains the queue)
    # promotes the task and calls AiAgentJob.perform_later(task) — entering
    # the Task branch of perform. If AgentChannel#unsubscribed cleared
    # routing_expression while the task was queued (WS drop without
    # DELETE /agent/:id), the broadcast would otherwise land in a clientless
    # agent:user:<id> stream — held until stuck recovery.
    claude_agent = User.create!(
      email: "cc-queued-offline-agent@agent.collavre.local",
      name: "Claude Queued Offline Agent",
      password: SecureRandom.hex(32),
      llm_vendor: "anthropic",
      llm_model: "claude-code",
      routing_expression: nil,
      created_by_id: @owner.id,
      searchable: false
    )

    topic = Topic.create!(creative: @creative, name: "cc-queued-offline", user: @owner)
    queued = Task.create!(
      name: "Resumed-from-queue",
      status: "pending",
      agent: claude_agent,
      topic_id: topic.id,
      creative_id: @creative.id,
      trigger_event_payload: {
        "creative" => { "id" => @creative.id },
        "topic" => { "id" => topic.id },
        "comment" => { "id" => @comment.id }
      }
    )

    delivered = false
    fake_adapter = Class.new do
      define_method(:initialize) { |agent:, context:, task: nil, content: nil| }
      define_method(:deliver) { delivered = true; nil }
    end

    Collavre::AiAgent::ClaudeChannelAdapter.stub :new, ->(**kw) { fake_adapter.new(**kw) } do
      AiAgentJob.perform_now(queued)
    end

    refute delivered,
      "ClaudeChannelAdapter#deliver must not run when the resumed task's session is offline"
    assert_equal "suspended", queued.reload.status,
      "the offline-resumed task is set aside for the reconnect, not left holding the slot"
    assert_equal "agent_offline", queued.suspend_reason
  end

  test "a session topic's resumed task is suspended while only a sibling session is live" do
    claude_agent = User.create!(
      email: "cc-session-offline-agent@agent.collavre.local", name: "Claude Session Agent",
      password: SecureRandom.hex(32), llm_vendor: "anthropic", llm_model: "claude-code",
      created_by_id: @owner.id, searchable: false
    )
    topic = Topic.create!(creative: @creative, name: "cc-session", user: @owner,
                          primary_agent_id: claude_agent.id, session_id: "sess-own")
    Collavre::AgentSubscription.create!(agent_id: claude_agent.id, token: "sibling", session_id: "sess-other")
    task = Task.create!(
      name: "Session turn", status: "pending", agent: claude_agent, topic_id: topic.id, creative_id: @creative.id,
      trigger_event_payload: { "creative" => { "id" => @creative.id }, "topic" => { "id" => topic.id },
                               "comment" => { "id" => @comment.id } }
    )

    AiAgentJob.perform_now(task)

    assert_equal "suspended", task.reload.status
  end

  test "an approval-paused task whose session went offline is still cancelled" do
    claude_agent = User.create!(
      email: "cc-approval-offline-agent@agent.collavre.local", name: "Claude Approval Agent",
      password: SecureRandom.hex(32), llm_vendor: "anthropic", llm_model: "claude-code",
      created_by_id: @owner.id, searchable: false
    )
    topic = Topic.create!(creative: @creative, name: "cc-approval-offline", user: @owner)
    task = Task.create!(
      name: "Approval turn", status: "pending_approval", agent: claude_agent, topic_id: topic.id,
      creative_id: @creative.id,
      trigger_event_payload: { "creative" => { "id" => @creative.id }, "topic" => { "id" => topic.id },
                               "comment" => { "id" => @comment.id } }
    )

    AiAgentJob.perform_now(task)

    assert_equal "cancelled", task.reload.status
  end

  test "a superseded channel worker cannot delegate the replacement attempt" do
    fence = Collavre::Orchestration::ExecutionFence
    task = Task.create!(name: "Channel turn", agent: @agent, status: "running",
                        trigger_event_payload: fence.stamp({}, job_id: "old-job"))
    generation = fence.generation(task)
    stale_task = Task.find(task.id)
    task.update!(trigger_event_payload: fence.stamp({}, job_id: "replacement-job"))
    replacement_payload = task.trigger_event_payload.deep_dup

    assert_not AiAgentJob.new.send(:delegate_to_channel!, stale_task, generation)
    assert_equal "running", task.reload.status
    assert_equal replacement_payload, task.trigger_event_payload
    assert AiAgentJob.new.send(:delegate_to_channel!, task, fence.generation(task))
    assert_equal "delegated", task.reload.status
  end

  test "a new dispatch records its job and a fresh execution generation" do
    job = AiAgentJob.new(@agent.id, "test_event", @context)
    AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
      job.perform_now
    end

    payload = Task.last.trigger_event_payload
    assert_equal job.job_id, payload[Collavre::Orchestration::ExecutionFence::JOB_KEY]
    assert_not_nil payload[Collavre::Orchestration::ExecutionFence::GENERATION_KEY]
  end

  test "a retried dispatch job restarts the row its dead run left instead of creating another" do
    job = AiAgentJob.new(@agent.id, "test_event", @context)
    AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
      job.perform_now
    end
    task = Task.last
    # The worker died mid-call: the row is still running under this job.
    task.update!(status: "running")
    first_generation = Collavre::Orchestration::ExecutionFence.generation(task)
    Collavre::Orchestration::TaskResumer.reclaim_for_retry!(job.job_id)

    assert_no_difference -> { Task.count } do
      AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
        job.perform_now
      end
    end

    task.reload
    assert_equal "done", task.status
    assert_equal job.job_id, task.trigger_event_payload[Collavre::Orchestration::ExecutionFence::JOB_KEY]
    assert_not_equal first_generation, Collavre::Orchestration::ExecutionFence.generation(task)
  end

  test "a retried task job restarts its reclaimed row" do
    task = Task.create!(
      name: "Turn", status: "pending", trigger_event_name: "comment_created", agent: @agent,
      creative_id: @creative.id, trigger_event_payload: @context
    )
    job = AiAgentJob.new(task)
    AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
      job.perform_now
    end
    task.update!(status: "running")
    Collavre::Orchestration::TaskResumer.reclaim_for_retry!(job.job_id)

    AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
      job.perform_now
    end

    assert_equal "done", task.reload.status
  end

  test "a job whose execution recovery retired does nothing" do
    job = AiAgentJob.new(@agent.id, "test_event", @context)
    retirement = Collavre::RetiredTaskExecution.create!(execution_job_id: job.job_id)
    assert_no_difference -> { Task.count } do
      job.perform_now
    end

    retirement.destroy!
    assert_difference -> { Task.count }, 1 do
      AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
        job.perform_now
      end
    end
  end

  test "a resumed task is started under the job that runs it" do
    task = Task.create!(
      name: "Resumed", status: "pending", trigger_event_name: "comment_created", agent: @agent,
      creative_id: @creative.id, resume_count: 1, trigger_event_payload: @context
    )
    job = AiAgentJob.new(task)
    AiAgentService.stub :new, ->(_task) { Struct.new(:call).new(nil) } do
      job.perform_now
    end

    payload = task.reload.trigger_event_payload
    assert_equal job.job_id, payload[Collavre::Orchestration::ExecutionFence::JOB_KEY]
    assert_not_nil payload[Collavre::Orchestration::ExecutionFence::GENERATION_KEY]
  end

  test "turn deadline settles the task as failed" do
    # AgentLifecycleManager marks the row under the worker-settling protocol and
    # raises; the job's rescue must let that terminal status stand.
    fake_service_class = Class.new do
      define_method(:initialize) { |task| @task = task }
      define_method(:call) do
        Collavre::Orchestration::DeliveryRecord.fail_while_worker_settles!(@task)
        raise Collavre::TurnDeadlineError.new(3600)
      end
    end

    captured_task = nil
    Collavre::AiAgentService.stub :new, ->(task) { captured_task = task; fake_service_class.new(task) } do
      AiAgentJob.perform_now(@agent.id, "test_event", @context)
    end

    assert_equal "failed", captured_task.reload.status
  end

  # A resumed Task takes the branch above the agent_id guard, so the assignment
  # was rechecked only at enqueue time. Comments::ActionExecutor re-enqueues an
  # approved tool call with perform_later(task) and no check at all, and the
  # pause between the two lasts as long as the human takes to approve — plenty
  # of room for the topic to be pinned to someone else.
  test "resumed task does not run when the topic was assigned to another agent while it waited" do
    topic = Topic.create!(creative: @creative, name: "resumed-reassigned", user: @owner)
    primary = User.create!(
      email: "resumed_primary@example.com", name: "Resumed Primary",
      password: "password", llm_vendor: "google", llm_model: "gemini-1.5-flash",
      searchable: true
    )
    task = Task.create!(
      name: "Response to comment_created",
      status: "pending_approval",
      trigger_event_name: "comment_created",
      trigger_event_payload: @context.merge("topic" => { "id" => topic.id }),
      agent: @agent,
      topic_id: topic.id,
      creative_id: @creative.id
    )

    # The pin lands after the task was enqueued for resumption.
    topic.set_primary_agent!(primary)

    replies_before = Comment.where(creative_id: @creative.id, user_id: @agent.id).count

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      AiAgentJob.perform_now(task)
    end

    assert_equal "cancelled", task.reload.status,
      "a resumed task the assignment now excludes must be cancelled, not left pending"
    assert_equal replies_before, Comment.where(creative_id: @creative.id, user_id: @agent.id).count,
      "the demoted agent must not reply in a topic that now belongs to another agent"
  end

  # Negative control: without it the test above would also pass if the guard
  # simply cancelled every resumed task.
  test "resumed task still runs when the assignment names its own agent" do
    topic = Topic.create!(creative: @creative, name: "resumed-still-mine", user: @owner)
    topic.set_primary_agent!(@agent)

    task = Task.create!(
      name: "Response to comment_created",
      status: "pending_approval",
      trigger_event_name: "comment_created",
      trigger_event_payload: @context.merge("topic" => { "id" => topic.id }),
      agent: @agent,
      topic_id: topic.id,
      creative_id: @creative.id
    )

    AiClient.stub :new, ->(**kwargs) { FakeAiClient.new } do
      AiAgentJob.perform_now(task)
    end

    assert_equal "done", task.reload.status,
      "the assigned agent's own resumed task must still run"
  end
end
