# frozen_string_literal: true

module Collavre
  module AiAgent
    # Runs the pre_dispatch workflow rules (Workflow::PreDispatchHooks) once
    # per turn, before prompt-injection screening, on both the LLM and the
    # Claude Channel path. Rules can only make a turn stricter: a block ends
    # it here, an ask pauses it, and context rules add text for the agent.
    # Screening still runs afterwards and no rule can skip it.
    module PreDispatch
      CONTEXT_ACTION_TYPE = "pre_dispatch_context"
      JUDGED_ACTION_TYPE = "pre_dispatch_judged"

      # Memoized: the first call decides the turn. A turn resuming from an
      # owner's answer to an ask takes that answer first (PreDispatchApproval):
      # a denial ends it, an approval of unchanged content lets it through
      # without judging it again, and a stale one is judged again from
      # scratch. A turn resuming from another approval (a screening decision)
      # rebuilds its trigger, so it is judged again unless the rules already
      # judged that exact text. Skipped for a turn that is no longer running
      # or that replays an approved conversation snapshot (an approval gate or
      # pending tool call), which delivers what was already sent.
      def run_pre_dispatch_hooks!
        return @pre_dispatch_outcome if @pre_dispatch_outcome
        return if @task.status != "running"

        @pre_dispatch_generation = Orchestration::ExecutionFence.generation(@task)
        approved = pre_dispatch_approval.take! { pre_dispatch_hooks.content_digest }
        return @pre_dispatch_outcome = record_pre_dispatch_judged!(approved) if approved

        pending = @task.pending_tool_call
        return judge_pre_dispatch! if pending.blank?
        return if ApprovalConversation.restoring_snapshot?(pending)

        resume_pre_dispatch!
      end

      # Context the matching rules add to this turn, in priority order and
      # within WorkflowContext::MAX_TOTAL_CHARS. A turn that resumes from an
      # approval runs no rules, so it carries what its first attempt recorded:
      # a resumed turn whose prompt is rebuilt then screens and sends the
      # same text that was approved.
      def pre_dispatch_contexts
        @pre_dispatch_contexts ||= recorded_pre_dispatch_contexts
      end

      private

      # The text this turn's rules last judged is what an approval resumed
      # with; anything else (an absorbed comment edited while the turn waited)
      # is judged before it can be delivered.
      def resume_pre_dispatch!
        return judge_pre_dispatch! if recorded_pre_dispatch_digest != pre_dispatch_hooks.content_digest

        @pre_dispatch_outcome = Workflow::PreDispatchOutcome.allow
      end

      # Kept only for turns that have rules, so a turn without any records
      # nothing; one without a record is judged again when it resumes.
      def record_pre_dispatch_judged!(outcome)
        if pre_dispatch_hooks.applicable? && recorded_pre_dispatch_digest != pre_dispatch_hooks.content_digest
          log_action(JUDGED_ACTION_TYPE, { content_digest: pre_dispatch_hooks.content_digest })
        end
        outcome
      end

      def recorded_pre_dispatch_digest
        action = @task.task_actions.where(action_type: JUDGED_ACTION_TYPE).order(:id).last
        action&.payload&.dig("content_digest")
      end

      # Both paths re-read the hook input before delivery (the Claude Channel
      # path after screening, the LLM path after building its prompt). When
      # the text the rules judged has changed since (an edited merged
      # comment), the rules judge the new text before it can be delivered.
      # Returns the new outcome, or nil when nothing was judged again.
      def rejudge_pre_dispatch_hooks!
        return unless @pre_dispatch_outcome

        fresh = build_pre_dispatch_hooks
        return if fresh.content_digest == pre_dispatch_hooks.content_digest

        @pre_dispatch_hooks = fresh
        judge_pre_dispatch!
      end

      # The LLM path builds its prompt after the rules judged the turn. Its
      # trigger renders the coalesced comments from the snapshot the rules
      # read; the rest of the hook input is read again after the build, and
      # if it changed while the rules ran (an edited merged comment, routed
      # source message or quoted creative), the rules judge the new text and
      # the prompt is rebuilt from it. Text that keeps changing cancels the
      # turn, like the Claude Channel screening loop.
      def build_judged_messages
        2.times do
          messages = build_messages
          return messages unless Comment.uncached { rejudge_pre_dispatch_hooks! }
        end
        cancel_unsettled_turn!(@pre_dispatch_generation)
      end

      def cancel_unsettled_turn!(generation)
        @task.with_lock do
          @task.update!(status: "cancelled") if @task.running? &&
            !Orchestration::ExecutionFence.superseded?(@task, generation)
        end
        raise CancelledError
      end

      # An empty result is recorded only when it supersedes an earlier
      # attempt's snapshot (a retried task keeps its actions), so a later
      # approval resume cannot restore context this attempt no longer has.
      def record_pre_dispatch_contexts!(outcome)
        @pre_dispatch_contexts = WorkflowContext.cap(outcome.contexts.map do |entry|
          rule_creative = Creative.find_by(id: entry[:rule_id])
          entry.merge(author_id: Workflow::HookAuthorization.new(rule_creative).author&.id)
        end)
        return if @pre_dispatch_contexts.empty? && recorded_pre_dispatch_contexts.empty?

        log_action(CONTEXT_ACTION_TYPE, { contexts: @pre_dispatch_contexts })
      end

      def recorded_pre_dispatch_contexts
        action = @task.task_actions.where(action_type: CONTEXT_ACTION_TYPE).order(:id).last
        Array(action&.payload&.dig("contexts")).map(&:symbolize_keys)
      end

      # The LLM path: the turn's creative is known before its prompt is
      # built, so the rules run first and a blocked turn builds nothing.
      def start_llm_turn!
        log_action("start", { message: "Starting agent execution" })
        @creative = find_creative
        run_pre_dispatch_hooks!
      end

      def judge_pre_dispatch!
        @pre_dispatch_outcome = pre_dispatch_hooks.call
        block_pre_dispatch!(@pre_dispatch_outcome, @pre_dispatch_generation) if @pre_dispatch_outcome.block?
        record_pre_dispatch_judged!(@pre_dispatch_outcome)
        # Recorded before an ask can pause the turn, so its resume has them.
        record_pre_dispatch_contexts!(@pre_dispatch_outcome)
        apply_pre_dispatch_ask!(@pre_dispatch_outcome) if @pre_dispatch_outcome.ask?
        @pre_dispatch_outcome
      end

      def pre_dispatch_hooks
        @pre_dispatch_hooks ||= build_pre_dispatch_hooks
      end

      def build_pre_dispatch_hooks
        Workflow::PreDispatchHooks.new(task: @task, agent: @agent, context: @context, creative: @creative)
      end

      def pre_dispatch_approval
        PreDispatchApproval.new(task: @task, agent: @agent, creative: @creative, principal: workspace_user,
                                execution_generation: @pre_dispatch_generation)
      end

      # Pauses the turn for the agent owner's approval before it is handed
      # over (and before screening). With no owner who can decide, the ask
      # fails closed as a block.
      def apply_pre_dispatch_ask!(outcome)
        approval = pre_dispatch_approval
        return block_pre_dispatch!(outcome, @pre_dispatch_generation) unless approval.approver

        approval.request!(outcome, pre_dispatch_hooks)
      end

      def block_pre_dispatch!(outcome, generation)
        reason = outcome.reasons.map { |entry| entry[:reason] }.join("\n")
        TurnBlock.new(task: @task, agent: @agent, creative: @creative, principal: workspace_user,
                      execution_generation: generation).block! do |locale|
          key = reason.present? ? "pre_dispatch_blocked_reason" : "pre_dispatch_blocked"
          I18n.t("collavre.workflow.hooks.#{key}", locale: locale, agent: @agent.display_name, reason: reason)
        end
      end
    end
  end
end
