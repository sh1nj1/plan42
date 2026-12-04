# frozen_string_literal: true

module Collavre
  module Screening
    # Screens one agent turn and applies the server policy to the verdict:
    #
    #   passed  -> deliver
    #   flagged -> pause for the agent owner's approval before delivery
    #   error   -> SystemSetting.screening_error_policy: pause for the agent
    #              owner's approval (default), deliver unscreened, or block
    #   blocked -> fail the task, tell the sender, raise CancelledError
    #
    # The approver is always the agent's owner, never the creative owner: the
    # sender may own the creative and must not approve their own turn.
    class TurnGuard
      EXCERPT_CHARS = 500

      def initialize(task:, agent:, creative:, context:, principal:, authors: [])
        @task, @agent, @creative = task, agent, creative
        @execution_generation = Orchestration::ExecutionFence.generation(task)
        @context, @principal, @authors = context || {}, principal, authors
      end

      def call(texts, unverified_context: false)
        return "skipped" if Current.screening

        # Taken first: a denial ends the turn even if screening was turned
        # off while it waited.
        decision = take_decision!
        return "skipped" unless Screening.enabled?
        return "skipped" if !unverified_context && outside_scope?

        digest = Screening.digest(texts)
        if decision && decision["content_digest"] == digest
          renew_legacy_approval!(texts, digest, decision)
          approved!(decision, digest)
          return "approved"
        end

        verdict = Gate.new.call(texts, agent: @agent, creative: @creative, task: @task)
        case verdict.verdict
        when "passed" then "passed"
        when "blocked" then block!(:blocked_notice)
        when "flagged" then request_approval!(texts, digest, verdict)
        else resolve_unanswered!(texts, digest, verdict)
        end
      end

      # Text that joins a turn after it was screened, such as an approval
      # reason replayed into a resumed conversation. It cannot pause the turn
      # (the turn is mid-conversation), so an unanswered screening flags it.
      def screen_followup(texts, block_flagged:)
        return "skipped" if Current.screening || !Screening.enabled?
        return "skipped" if outside_scope?

        verdict = Gate.new.call(texts, agent: @agent, creative: @creative, task: @task)
        case verdict.verdict
        when "passed" then "passed"
        when "blocked" then block!(:blocked_notice)
        when "flagged" then apply_flag(block_flagged)
        else flag_unanswered_followup!(texts, block_flagged, verdict)
        end
      end

      def apply_flag(block_flagged)
        block_flagged ? block!(:blocked_notice) : "flagged"
      end

      private

      def outside_scope?
        Scope.for(agent: @agent, context: @context, principal: @principal, authors: @authors) == :skip
      end

      # A screener that could not answer follows the configured error policy.
      # Passing waives only the unanswered screening: a flag from a screener
      # that did answer still asks the owner.
      def resolve_unanswered!(texts, digest, verdict)
        case SystemSetting.screening_error_policy
        when "block" then block!(:unscreened_notice)
        when "pass"
          flagged = Verdict.new(verdict: "flagged", residual: "flagged")
          return request_approval!(texts, digest, flagged) if verdict.residual == "flagged"

          record_unscreened_pass!(digest)
        else request_approval!(texts, digest, verdict)
        end
      end

      def record_unscreened_pass!(digest)
        @task.task_actions.create!(action_type: ACTION_TYPE, status: "done",
          payload: { "verdict" => "passed", "reason" => "error_policy_pass",
                     "policy_version" => POLICY_VERSION, "content_digest" => digest })
        "passed"
      end

      # A flag is recorded even when a screener answered it: Gate audits only
      # each screener's strictest verdict, so a screener that flagged one chunk
      # and failed on another leaves no flag for a later resume to restore.
      def flag_unanswered_followup!(texts, block_flagged, verdict)
        policy = SystemSetting.screening_error_policy
        block!(:unscreened_notice) if policy == "block"
        waived = policy == "pass"
        return record_unscreened_pass!(Screening.digest(texts)) if waived && verdict.residual != "flagged"

        block!(:blocked_notice) if block_flagged

        @task.task_actions.create!(action_type: ACTION_TYPE, status: "done",
          payload: { "verdict" => "flagged", "reason" => waived ? "followup_residual_flag" : "followup_screening_error",
                     "policy_version" => POLICY_VERSION, "content_digest" => Screening.digest(texts) })
        "flagged"
      end

      # The owner's answer to an earlier pause, removed from the task so it
      # is used once. An approval covers exactly the content it was asked
      # about; anything else is screened again.
      def take_decision!
        pending = @task.pending_tool_call
        return unless pending&.dig("kind") == PENDING_KIND

        @task.update!(pending_tool_call: nil)
        decision = pending["decision"]
        return unless decision && decision["decided_by"] == pending["approver_id"]
        block!(:denied_notice) if decision["decision"] == "denied"

        decision.merge(pending.slice("content_digest", "residual", "policy_version"))
      end

      # Older prompts presented approval as permission to deliver with every
      # tool separately gated. Ask again before delivering under the new policy.
      def renew_legacy_approval!(texts, digest, decision)
        return unless decision["residual"] == "flagged" && decision["policy_version"].nil?

        request_approval!(texts, digest, Verdict.new(verdict: "flagged", residual: "flagged"))
      end

      def approved!(decision, digest)
        @task.task_actions.create!(action_type: ACTION_TYPE, status: "done",
          payload: { "verdict" => "owner_approved", "decided_by" => decision["decided_by"],
                     "residual" => decision["residual"],
                     "policy_version" => POLICY_VERSION, "content_digest" => digest })
      end

      # An owner who cannot read the creative cannot decide, and an undecided
      # pause would hold the topic until someone stops it.
      def request_approval!(texts, digest, verdict)
        approver = @agent.creator
        block!(:blocked_notice) unless approver && @creative&.has_permission?(approver, :read)

        raise ScreeningPendingError.new(
          task: @task, approver: approver, content_digest: digest, residual: verdict.residual,
          execution_generation: @execution_generation,
          question: approval_question(texts, verdict, approver)
        )
      end

      def approval_question(texts, verdict, approver)
        locale = approver.locale.presence || I18n.default_locale
        key = verdict.verdict == "flagged" ? "flagged_approval_request" : "approval_request"
        question = I18n.t("collavre.screening.#{key}", locale: locale,
          agent: @agent.display_name, error: verdict.error || verdict.screener_id,
          sender: @principal&.display_name || I18n.t("collavre.screening.unknown_sender", locale: locale),
          excerpt: latest_message_excerpt(texts, locale))
        return question unless verdict.residual == "flagged"

        "#{question}\n\n#{I18n.t('collavre.screening.also_flagged', locale: locale)}"
      end

      # The earlier context is already visible in the chat, so the prompt
      # shows only the newest message as it was screened, collapsed. Escaped
      # so the untrusted text cannot close the block or inject markup.
      def latest_message_excerpt(texts, locale)
        latest = texts.reverse.find { |entry| entry[:source].to_s == "trigger" } || texts.last
        text = ERB::Util.html_escape(latest&.dig(:text).to_s.truncate(EXCERPT_CHARS))
        summary = I18n.t("collavre.screening.screened_message", locale: locale)
        "<details><summary>#{summary}</summary>\n\n#{text.gsub(/^/, '> ')}\n\n</details>"
      end

      def block!(notice)
        AiAgent::TurnBlock.new(task: @task, agent: @agent, creative: @creative, principal: @principal,
                               execution_generation: @execution_generation).block! do |locale|
          I18n.t("collavre.screening.#{notice}", locale: locale, agent: @agent.display_name)
        end
      end
    end
  end
end
