# frozen_string_literal: true

module Collavre
  module AiAgent
    # Runs the pre_dispatch workflow rules (Workflow::PreDispatchHooks) once
    # per turn, before prompt-injection screening, on both the LLM and the
    # Claude Channel path. Rules can only make a turn stricter: a block ends
    # it here, an ask pauses it, and context rules add text for the agent.
    # Screening still runs afterwards and no rule can skip it.
    module PreDispatch
      # Memoized: the first call decides the turn. Skipped for a turn that is
      # no longer running or that resumes from an approval (a pending tool
      # call, approval gate or screening decision), so a decided turn is not
      # judged again.
      def run_pre_dispatch_hooks!
        return @pre_dispatch_outcome if @pre_dispatch_outcome
        return if @task.status != "running" || @task.pending_tool_call.present?

        generation = Orchestration::ExecutionFence.generation(@task)
        @pre_dispatch_outcome = Workflow::PreDispatchHooks.new(task: @task, agent: @agent, context: @context,
                                                               creative: @creative).call
        block_pre_dispatch!(@pre_dispatch_outcome, generation) if @pre_dispatch_outcome.block?
        apply_pre_dispatch_ask!(@pre_dispatch_outcome) if @pre_dispatch_outcome.ask?
        @pre_dispatch_outcome
      end

      # Context the matching rules add to this turn, in priority order.
      def pre_dispatch_contexts
        @pre_dispatch_outcome&.contexts || []
      end

      private

      # The LLM path: the turn's creative is known before its prompt is
      # built, so the rules run first and a blocked turn builds nothing.
      def start_llm_turn!
        log_action("start", { message: "Starting agent execution" })
        @creative = find_creative
        run_pre_dispatch_hooks!
      end

      # Pauses the turn for approval before it is handed over.
      def apply_pre_dispatch_ask!(_outcome); end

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
