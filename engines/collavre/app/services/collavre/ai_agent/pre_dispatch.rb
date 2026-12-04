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

      # Memoized: the first call decides the turn. A turn resuming from an
      # owner's answer to an ask takes that answer first (PreDispatchApproval):
      # a denial ends it, an approval of unchanged content lets it through
      # without judging it again, and a stale one is judged again from
      # scratch. Skipped for a turn that is no longer running or that resumes
      # from another approval (a pending tool call, approval gate or
      # screening decision), so a decided turn is not judged again.
      def run_pre_dispatch_hooks!
        return @pre_dispatch_outcome if @pre_dispatch_outcome
        return if @task.status != "running"

        @pre_dispatch_generation = Orchestration::ExecutionFence.generation(@task)
        approved = pre_dispatch_approval.take! { pre_dispatch_hooks.content_digest }
        return @pre_dispatch_outcome = approved if approved
        return if @task.pending_tool_call.present?

        judge_pre_dispatch!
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

      # The Claude Channel path re-reads its trigger after screening. When
      # the text the rules judged has changed since (an edited merged
      # comment), the rules judge the new text before it can be delivered.
      def rejudge_pre_dispatch_hooks!
        return unless @pre_dispatch_outcome

        fresh = build_pre_dispatch_hooks
        return if fresh.content_digest == pre_dispatch_hooks.content_digest

        @pre_dispatch_hooks = fresh
        judge_pre_dispatch!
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
