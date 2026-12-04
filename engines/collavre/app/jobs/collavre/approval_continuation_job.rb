# frozen_string_literal: true

module Collavre
  # Both external adapters share the durable continuation and topic queue.
  # The comment lock creates at most one new task across repeated deliveries.
  class ApprovalContinuationJob < ApplicationJob
    queue_as :ai_agents

    def perform(comment_id = nil, agent_id = nil)
      scope = Comment.where.not(action: nil)
      scope = comment_id ? scope.where(id: comment_id) : scope.where(user_id: agent_id)
      scope.find_each { |comment| resume(comment) }
    end

    private

    def resume(comment)
      topic = Topic.find_by(id: comment.topic_id)
      return unless topic

      task = topic.with_lock { prepare_task(comment) }
      return unless task

      ActiveRecord.after_all_transactions_commit do
        if task.queued?
          Orchestration::AgentOrchestrator.dequeue_next_for_topic(task.topic_id, task.creative_id)
        elsif task.pending?
          AiAgentJob.perform_later(task)
        end
      end
    end

    def prepare_task(comment)
      comment.with_lock do
        next if comment.private?
        payload = continuation_payload(comment)
        next unless payload
        next unless payload["turn_finished"] && payload["decision"]
        origin = Task.find_by(id: payload["origin_task_id"], agent_id: comment.user_id,
                              topic_id: comment.topic_id, creative_id: comment.creative_id, status: "done")
        next unless origin && eligible_agent?(comment.user)
        next unless comment.creative.has_permission?(comment.user, :feedback)

        existing = Task.find_by(id: payload["resume_task_id"]) if payload["resume_task_id"]
        next existing if payload["resume_task_id"]

        created = create_task(comment, payload, origin)
        comment.update!(action: JSON.generate(JSON.parse(comment.action).merge("resume_task_id" => created.id)))
        created
      end
    end

    def create_task(comment, payload, origin)
      notice = create_notice(comment, payload)
      context = notice.dispatch_payload.deep_stringify_keys
      context["chat"]["mentioned_users"] = [ { "id" => comment.user_id } ]
      context[request_context_key] = payload["request_id"]
      context["workspace_user_id"] = AiAgent::TaskWorkspaceUser.resolve(origin)&.id
      continue_trigger_loop(comment.creative, origin, context)
      Task.create!(name: event_name.humanize, agent: comment.user,
                   creative: comment.creative, topic_id: comment.topic_id, status: "queued",
                   trigger_event_name: event_name, trigger_event_payload: context)
    end

    # The decision answers the loop turn that asked for it, so the continuation
    # inherits that turn's identity and owns its completion check. A loop paused
    # by that turn's BLOCKED reply resumes without waiting for another comment.
    # Keep and rule loops (saved-agent loops) release or reconcile an abandoned
    # continuation; legacy drop loops leave the asking turn's own check in
    # charge. A rule loop has no generation, so only the comment identity is
    # handed over. A loop in verification
    # (or already stopped) belongs to its verifier, so it is left untouched.
    HANDOFF_STATES = %w[running awaiting_user].freeze

    def continue_trigger_loop(creative, origin, context)
      LoopState.with_lock(creative, topic: origin.topic_id) do
        config = LoopState.read(creative, topic: origin.topic_id)
        next unless config && HANDOFF_STATES.include?(config["state"])
        next unless %w[keep rule].include?(config["source"]) && creative.trigger_loop_task?(origin)
        next unless config["trigger_topic_id"].nil? || config["trigger_topic_id"] == origin.topic_id

        comment_id = config["current_comment_id"] || origin.trigger_event_payload&.dig("comment", "id")
        context[KeepLoop::CONTINUATION_KEY] = { "comment_id" => comment_id, "generation" => config["generation"] }.compact
        origin.update_columns(trigger_event_payload: (origin.trigger_event_payload || {}).merge(KeepLoop::CONTINUED_KEY => true))
        # Bump even while running so an in-flight check of the asking turn goes stale.
        resume = config["state"] == "awaiting_user" && !creative.saved_loop_agent_unavailable?(topic: origin.topic_id)
        LoopState.update!(creative, topic: origin.topic_id) do |current|
          current["state"] = "running" if resume
          LoopState.bump_control_version(current)
        end
      end
    end

    def create_notice(comment, payload)
      content = I18n.t("collavre.claude_channel.approval_resume",
                       locale: comment.approver&.locale.presence || I18n.default_locale,
                       request_id: payload["request_id"], question: payload["question"],
                       decision: payload["decision"], reason: payload["reason"].to_s,
                       decided_by: comment.action_executed_by&.display_name)
      comment.creative.comments.create!(
        topic_id: comment.topic_id, user: comment.user, content: content,
        skip_default_user: true, skip_dispatch: true
      )
    end
  end
end
