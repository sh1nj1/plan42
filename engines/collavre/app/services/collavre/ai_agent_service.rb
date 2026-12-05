module Collavre
  # Orchestrates AI agent execution for a task.
  # Delegates specific concerns to specialized service objects:
  # - AgentLifecycleManager: agent status, cancellation, heartbeats
  # - ResponseStreamer: streaming content updates
  # - ResponseFinalizer: comment finalization, review workflow
  # - A2aDispatcher: agent-to-agent event dispatch
  class AiAgentService
    include AiAgent::WorkspaceAuthentication
    include AiAgent::TurnScreening
    include AiAgent::PreDispatch
    prepend Quota::AgentExecution
    prepend AiAgent::GatewayInterruption
    # Compatibility alias for constants moved to AgentLifecycleManager
    CANCEL_CHECK_INTERVAL = AiAgent::AgentLifecycleManager::CANCEL_CHECK_INTERVAL

    def initialize(task)
      @task = task
      @agent = task.agent
      @context = task.trigger_event_payload
      @original_comment = find_original_comment
    end

    def call
      begin
        Creatives::AgentTurnHistory.call(@agent, workspace_user, @task) do
          execute_authorized_conversation
        end
      rescue ApprovalPendingError => e
        handle_approval_pending(e)
      end
    rescue TurnDeadlineError => e
      handle_cancelled(
        action_type: "failed",
        message: "Turn exceeded the #{e.deadline_seconds}s deadline"
      )
      abort_agent_session_if_needed
      raise
    rescue CancelledError
      if @task.reload.status == "failed"
        handle_cancelled(action_type: "failed", message: "Task failed externally")
      else
        handle_cancelled
      end
      abort_agent_session_if_needed
      raise
    end

    private

    def handle_approval_pending(error)
      summary = generate_approval_summary(error) unless error.is_a?(ApprovalGatePendingError)
      AiAgent::ApprovalHandler.for(error).new(
        task: @task, agent: @agent, context: @context,
        creative: @creative, reply_comment: @reply_comment
      ).handle(error, summary: summary)
      raise error
    end

    def execute_llm_conversation
      start_llm_turn!
      messages_data = build_judged_messages
      log_action("prompt_generated", messages_data.slice(:messages, :history_omitted, :history_truncated))

      rendering_context = prepare_rendering_context
      system_prompt = render_system_prompt(rendering_context)

      resolved = resolve_session_context(messages_data, system_prompt)

      # Write down what this turn is about to hand the agent, before it hands it
      # over. A comment that landed after this task was dispatched and got swept
      # into the history window has been read by the agent, and the dispatch
      # still on its way for it should be dropped rather than queued behind this
      # turn. Recorded off `resolved` — after the session filter — because a
      # session-backed agent is sent only its :trigger and swallows nothing.
      # Approval snapshots omit newly rebuilt history; those comments still need dispatch.
      Orchestration::DeliveryRecord.record!(@task, resolved) unless restoring_approval_snapshot?

      @reply_comment = create_reply_comment_if_needed

      @lifecycle_manager = AiAgent::AgentLifecycleManager.new(
        task: @task,
        agent: @agent,
        creative: @creative
      )

      @streamer = AiAgent::ResponseStreamer.new(
        reply_comment: @reply_comment,
        creative: @creative
      )

      @lifecycle_manager.broadcast_status("thinking")

      @client = build_ai_client(resolved[:system_prompt])
      stream_with_handoff(resolved)

      # ...and write down when the handing over did not happen. The record
      # above licences discarding other dispatches on the strength of the agent
      # having read their comments; a request that never reached the provider
      # read nothing. AiAgentJob finishes this task `done` either way, so
      # without this the delivered ending is the one it ends in. See
      # Orchestration::DeliveryRecord::HANDOFF_FAILED_KEY.
      Orchestration::DeliveryRecord.mark_handoff_failed!(@task) if @client.last_handoff_failed?

      # Signal thinking state during finalize so the indicator shows ⏳
      @lifecycle_manager.broadcast_status("thinking")

      log_action("completion", { response: @streamer.content })

      finalized_comment = finalize_response
      # Stop/failure can land while the finalizer persists and broadcasts the
      # reply. Revalidate before dispatching that reply to other agents.
      @lifecycle_manager.check_cancelled!(force: true)
      dispatch_a2a(finalized_comment) unless @finalizer&.review_flow
      # A2A dispatch may itself perform I/O. Keep the normal return path from
      # handing a stale "success" to AiAgentJob after a terminal transition.
      @lifecycle_manager.check_cancelled!(force: true)

      @lifecycle_manager.broadcast_status("idle")

      @streamer.content
    rescue CliProxy::EngineUnauthenticatedError => error
      handle_engine_login(error)
    end

    def find_original_comment
      target_comment_id = @context.dig("comment", "id")
      target_comment_id ? Comment.find_by(id: target_comment_id) : nil
    end

    def build_messages
      AiAgent::MessageBuilder.new(
        agent: @agent,
        context: @context,
        original_comment: @original_comment, task: @task,
        workflow_contexts: pre_dispatch_contexts, merged_trigger: pre_dispatch_hooks.merged_trigger
      ).build
    end

    # Screened as resolved, so what was screened is what the provider gets.
    def resolve_session_context(messages_data, system_prompt)
      AiAgent::SessionContextResolver.new(
        agent: @agent,
        messages_data: messages_data,
        system_prompt: system_prompt
      ).resolve.tap do |resolved|
        check_screening_authorization!
        screen_llm_turn!(resolved)
      end
    end

    def find_creative
      creative_id = @context.dig("creative", "id")
      creative_id ? Creative.find_by(id: creative_id) : nil
    end

    def prepare_rendering_context
      rendering_context = @context.dup
      if @creative
        rendering_context["creative"] = @creative.as_json
      end

      agent_context = build_agent_context(@creative)
      rendering_context.merge!(agent_context)
      rendering_context
    end

    def render_system_prompt(rendering_context)
      rendered = AiSystemPromptRenderer.new(
        template: @agent.system_prompt,
        context: rendering_context
      ).render

      collaboration_prompt = build_collaboration_prompt(@creative)
      if collaboration_prompt.present?
        "#{rendered}\n\n#{collaboration_prompt}"
      else
        rendered
      end
    end

    def create_reply_comment_if_needed
      check_kollavy_authorization!
      AiAgent::ReplyPlaceholder.call(original_comment: @original_comment, agent: @agent, task: @task)
    end

    def build_ai_client(system_prompt)
      run_options = resolve_run_options
      AiClient.new(
        vendor: @agent.llm_vendor,
        model: run_options&.model || @agent.llm_model,
        system_prompt: system_prompt,
        llm_api_key: @agent.llm_api_key,
        gateway_url: @agent.gateway_url,
        context: {
          creative: @creative,
          user: @agent,
          task: @task,
          comment: @reply_comment || @original_comment,
          workspace_user: workspace_user,
          screening_flagged: @screening_flagged,
          reasoning_effort: run_options&.reasoning_effort
        },
        request_timeout_seconds: @lifecycle_manager.method(:remaining_deadline_seconds),
        # The streaming block below checks cancellation only when a text delta
        # arrives; a tool-only loop emits none, so the tool-call boundary is
        # that loop's only checkpoint against terminal status and the deadline.
        before_tool_call: ->(force = false) { @lifecycle_manager.check_cancelled!(force: force) }
      )
    end

    # Only a human's message chooses how a CLI Proxy turn runs. An agent
    # reply carries the options *it* ran with, which are not a request to the
    # next agent in an A2A chain.
    def resolve_run_options
      return nil unless @agent.llm_vendor.to_s.strip.downcase == "cli_proxy"

      requester = @original_comment&.user
      message_options = @original_comment&.agent_run_options unless requester.nil? || requester.ai_user?
      options = CliProxy::RunOptions.resolve(agent: @agent, message_options: message_options)
      @reply_comment&.update_column(:agent_run_options, options.to_h.presence)
      options
    end

    def stream_response(client, messages_data)
      # Prompt/session preparation can take long enough for Stop or
      # StuckDetector to end the task before the provider request begins.
      # Bypass the new manager's initial polling throttle at this handoff
      # boundary so a terminal turn cannot start remote tool side effects.
      @lifecycle_manager.check_cancelled!(force: true)
      check_kollavy_authorization!
      check_replay_authorization!
      response = client.chat(messages_data, tools: @agent.tools || []) do |delta|
        @lifecycle_manager.check_cancelled!
        @streamer.append(delta)
        @lifecycle_manager.heartbeat_if_needed
      end
      # A provider can return its final response inside the one-second polling
      # throttle after StuckDetector failed the task or the turn crossed its
      # deadline. This is the common completion boundary for RubyLLM and both
      # OpenClaw transports; validate it without throttling before finalization
      # can overwrite the terminal outcome.
      @lifecycle_manager.check_cancelled!(force: true)
      response
    end

    def finalize_response
      @finalizer = AiAgent::ResponseFinalizer.new(
        task: @task,
        agent: @agent,
        original_comment: @original_comment,
        reply_comment: @reply_comment,
        response_content: @streamer.content
      )
      @finalizer.finalize
    end

    def dispatch_a2a(finalized_comment)
      return unless finalized_comment

      dispatcher = AiAgent::A2aDispatcher.new(
        agent: @agent,
        reply_comment: finalized_comment,
        context: @context,
        workspace_user: workspace_user
      )
      dispatcher.dispatch
    end

    # A prepended suspension (gateway restart, quota) that found the task no
    # longer suspendable unwinds outside #call's CancelledError rescue, so the
    # cleanup that rescue would have run happens here. A newer execution owns
    # the task's status and log; this attempt only takes back its own empty
    # placeholder.
    def release_lost_suspension(attempt_generation)
      if Orchestration::ExecutionFence.superseded?(@task.reload, attempt_generation)
        @reply_comment.destroy! if @reply_comment && !@streamer&.content_present?
      elsif @task.status == "failed"
        handle_cancelled(action_type: "failed", message: "Task failed externally")
      else
        handle_cancelled
      end
    end

    def handle_cancelled(action_type: "cancelled", message: "Task cancelled by user")
      return unless @lifecycle_manager

      @lifecycle_manager.handle_cancelled(
        reply_comment: @reply_comment,
        response_content: @streamer.content,
        action_type: action_type,
        message: message
      )

      # Reassociate activity logs if there was partial content
      if @reply_comment && @streamer.content_present?
        ActivityLog.where(comment: @original_comment, user: @agent)
                   .update_all(comment_id: @reply_comment.id)
      end
    end

    def log_action(type, payload, result = nil)
      @task.task_actions.create!(
        action_type: type,
        payload: payload,
        result: result,
        status: "done"
      )
    end

    def generate_approval_summary(error)
      return nil unless @client

      prompt = I18n.t(
        "collavre.ai_agent.approval.summary_prompt",
        tool_name: error.tool_name,
        arguments: error.tool_arguments.present? ? JSON.pretty_generate(error.tool_arguments) : "(none)"
      )

      @client.ask(prompt)
    end

    def build_agent_context(creative)
      return {} unless creative

      Orchestration::AgentContextBuilder.new(
        agent: @agent,
        creative: creative,
        sender: @context["sender"]
      ).build
    end

    def build_collaboration_prompt(creative)
      return nil unless creative

      Orchestration::AgentContextBuilder.new(
        agent: @agent,
        creative: creative,
        sender: @context["sender"],
        policy_resolver: build_policy_resolver
      ).to_collaboration_prompt
    end

    def build_policy_resolver
      Orchestration::PolicyResolver.new(@context)
    end

    def abort_agent_session_if_needed
      Collavre::AgentSessionAbort.call(
        agent: @agent,
        task: @task,
        creative: @creative,
        comment: @reply_comment || @original_comment
      )
    end
  end
end
