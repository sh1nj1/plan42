# frozen_string_literal: true

module Collavre
  module AiAgent
    # Adapter for Claude Channel agents that communicate via MCP (ActionCable)
    # instead of RubyLLM. Messages are delivered through AgentChannel WebSocket;
    # responses arrive asynchronously via the reply API endpoint.
    class ClaudeChannelAdapter
      class UndeliverableError < StandardError; end

      HANDOFF_STARTED = "started"
      HANDOFF_COMPLETED = "completed"

      # The turn's text as this adapter delivers it. Screening reads it here
      # so that what was screened is exactly what is sent (content:).
      def self.trigger_content(context, agent)
        text = Workflow::SourceMessage.prepend_to(context.dig("comment", "content"), context, agent)
        comment_id = context.dig("comment", "id")
        comment = Comment.find_by(id: comment_id) if comment_id
        # This text is the agent's only input, so a thread's earlier turns
        # ride in it, right before the message they lead up to.
        text = InlineThreadHistory.prepend_to(text, comment, context, agent: agent)
        # An inline-thread review is answered with the whole revised message,
        # which TaskReplyService keeps as a proposal — so it gets the review
        # instructions an LLM agent gets. Other reviews stay plain replies here.
        text = ReviewHandler.prepend_context(text, comment, agent) if comment&.inline_thread?
        text = CreativeQuoteContext.prepend_to(text, comment)
        text = InlineThreadContext.prepend_to(text, comment, reviewed_by: agent)
        Orchestration::ResumeContext.prepend_to(
          MergedTriggerComments.prepend_to(text, context, agent: agent), context)
      end

      def initialize(agent:, context:, task: nil, content: nil)
        @agent = agent
        @context = context
        @task = task
        @content = content
        @execution_generation = task && Orchestration::ExecutionFence.generation(task)
        @topic_id = context.dig("topic", "id")
      end

      def deliver
        unless @topic_id
          # A Claude Channel agent has no place to deliver a dispatch that
          # carries no topic — raise so AiAgentJob fails the task instead of
          # broadcasting into nowhere.
          raise UndeliverableError,
                "Claude Channel delivery requires a topic_id (agent=#{@agent.id})"
        end

        comment = find_comment
        payload = {
          type: "dispatch",
          agent_id: @agent.id,
          **task_fields,
          # session_topic marks whether this dispatch targets a Session-mapped
          # topic (topics.session_id present). One shared agent fans out to many
          # session topics; without this flag every session subscribed to
          # agent:user:<id> would also answer a sibling session's topic. The
          # plugin handles a session-topic dispatch only on its OWN session
          # topic; a non-session (work) topic may be handled by any session
          # (the server's atomic task claim dedups concurrent handlers).
          session_topic: session_topic?,
          comment: {
            id: @context.dig("comment", "id"),
            # This payload is the agent's ONLY input — the MCP client gets no
            # chat history — so comments that Orchestration::TaskCoalescer
            # folded into this turn have to be rendered inline here or they
            # never reach the agent at all.
            content: trigger_content,
            author_id: @context.dig("sender", "id") || @context.dig("comment", "user_id"),
            author_name: @context.dig("sender", "name") || comment&.user&.display_name,
            topic_id: @topic_id,
            creative_id: @context.dig("creative", "id"),
            created_at: comment&.created_at&.iso8601
          }
        }

        broadcast_dispatch(payload)
      end

      private

      def trigger_content
        @content || self.class.trigger_content(@context, @agent)
      end

      def broadcast_dispatch(payload)
        # Per-agent stream is the source of truth for MCP plugin clients:
        # they subscribe once by agent_id and receive every dispatch routed
        # to this agent regardless of which topic triggered it. The per-topic
        # stream is kept for legacy/UI viewers but is not how Claude Channel
        # plugins consume dispatches.
        return unless transition_handoff(Orchestration::ExecutionFence::HANDOFF_PENDING, HANDOFF_STARTED)

        AgentChannel.broadcast_to_agent(@agent.id, payload)
        AgentChannel.broadcast_to_topic(@topic_id, payload)
        transition_handoff(HANDOFF_STARTED, HANDOFF_COMPLETED)
      end

      # Persist before the first external side effect. A crash after this point
      # has uncertain delivery, so restart recovery must not rebroadcast it.
      def transition_handoff(from, to)
        return true unless @task

        @task.with_lock do
          next false unless Orchestration::ExecutionFence.generation(@task) == @execution_generation
          payload = @task.trigger_event_payload || {}
          handoff = payload[Orchestration::ExecutionFence::HANDOFF_KEY]
          next true unless handoff # Legacy dispatches remain outside restart recovery.
          next false unless @task.delegated? && handoff == { "generation" => @execution_generation, "state" => from }

          @task.update!(trigger_event_payload: payload.merge(
            Orchestration::ExecutionFence::HANDOFF_KEY => { "generation" => @execution_generation, "state" => to }
          ))
        end
      end

      # task_id lets the MCP client echo it back via /reply so the server can
      # complete the exact dispatched task even when topic concurrency > 1
      # allows multiple in-flight delegated tasks per topic. A turn resumed
      # after suspension keeps its task_id, so execution_generation, echoed
      # back with it, tells the resumed attempt's reply from a late one of the
      # interrupted attempt (Orchestration::ExecutionFence).
      def task_fields
        { task_id: @task&.id, execution_generation: @task && Orchestration::ExecutionFence.generation(@task),
          approval_request_id: @context["claude_approval_request_id"] }.compact
      end

      # True when the dispatched topic is a Claude Channel Session topic (it
      # carries a stable session_id). Work/project topics the agent is merely
      # matched onto via routing_expression have no session_id → false.
      def session_topic?
        Topic.where(id: @topic_id).where.not(session_id: nil).exists?
      end

      def find_comment
        comment_id = @context.dig("comment", "id")
        comment_id ? Comment.find_by(id: comment_id) : nil
      end
    end
  end
end
