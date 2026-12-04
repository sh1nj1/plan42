# frozen_string_literal: true

module Collavre
  module AiAgent
    # The `ask` decision of pre_dispatch rules (AiAgent::PreDispatch). Pauses
    # the turn for the agent owner's approval before it is handed over, and
    # takes the owner's answer when the turn resumes.
    #
    # Same approve/deny surface as screening, under its own pending kind, so a
    # rule approval never stands in for a screening approval or the other way
    # round. The approver is always the agent's owner, never the sender or the
    # creative owner (the sender may own the creative). An approval covers
    # only the content it was asked about, and the resumed turn is still
    # screened: rules can never weaken screening.
    class PreDispatchApproval
      PENDING_KIND = "pre_dispatch_hook"
      EVENT = Workflow::PreDispatchHooks::EVENT

      def initialize(task:, agent:, creative:, principal:, execution_generation:)
        @task, @agent, @creative, @principal = task, agent, creative, principal
        @execution_generation = execution_generation
      end

      # The owner's answer to an earlier ask, removed from the task so it is
      # used once. A denial ends the turn. An approval of the content as it is
      # now (the block yields its digest) returns the outcome to continue
      # with; otherwise nil, and the rules judge the turn again from scratch.
      def take!
        pending = @task.pending_tool_call
        return unless pending&.dig("kind") == PENDING_KIND

        @task.update!(pending_tool_call: nil)
        decision = pending["decision"]
        return unless decision && decision["decided_by"] == pending["approver_id"]
        deny!(pending, decision) if decision["decision"] == "denied"
        return unless pending["content_digest"] == yield

        record!(pending, decision, "owner_approved")
        approved_outcome(pending)
      end

      # Only an owner who can read the creative can decide; an undecided
      # pause would hold the topic until someone stops it.
      def approver
        owner = @agent.creator
        owner if owner && @creative&.has_permission?(owner, :read)
      end

      # +hooks+ is the Workflow::PreDispatchHooks run that asked.
      def request!(outcome, hooks)
        raise PreDispatchPendingError.new(
          task: @task, approver: approver, outcome: outcome,
          content_digest: hooks.content_digest, comment_id: hooks.context.dig("comment", "id"),
          execution_generation: @execution_generation,
          question: question(outcome, hooks.trigger_content)
        )
      end

      private

      def approved_outcome(pending)
        contexts = Array(pending["contexts"]).map { |entry| entry.to_h.symbolize_keys.slice(:rule_id, :content) }
        Workflow::PreDispatchOutcome.new(decision: "allow", contexts: contexts, rule_ids: Array(pending["rule_ids"]))
      end

      def deny!(pending, decision)
        record!(pending, decision, "owner_denied")
        TurnBlock.new(task: @task, agent: @agent, creative: @creative, principal: @principal,
                      execution_generation: @execution_generation).block! do |locale|
          I18n.t("collavre.workflow.hooks.pre_dispatch_denied", locale: locale, agent: @agent.display_name)
        end
      end

      def record!(pending, decision, verdict)
        @task.task_actions.create!(
          action_type: Workflow::PreDispatchHooks::ACTION_TYPE, status: "done",
          payload: { event: EVENT, decision: verdict, decided_by: decision["decided_by"],
                     rule_ids: pending["rule_ids"], comment_id: pending["comment_id"],
                     content_digest: pending["content_digest"] }
        )
      end

      def question(outcome, content)
        locale = approver.locale.presence || I18n.default_locale
        scope = "collavre.workflow.hooks"
        I18n.t("#{scope}.pre_dispatch_approval_request", locale: locale,
          agent: @agent.display_name, reasons: reasons_text(outcome, locale),
          sender: @principal&.display_name || I18n.t("collavre.screening.unknown_sender", locale: locale),
          excerpt: ApprovalExcerpt.collapsed(content, summary: I18n.t("#{scope}.pre_dispatch_message", locale: locale)))
      end

      # A reason is rendered from the rule's template and can quote the
      # message, so it is escaped like the excerpt.
      def reasons_text(outcome, locale)
        lines = outcome.reasons.map { |entry| "- #{ERB::Util.html_escape(entry[:reason].to_s.squish)}" }
        lines.presence&.join("\n") || I18n.t("collavre.workflow.hooks.pre_dispatch_no_reason", locale: locale)
      end
    end
  end
end
