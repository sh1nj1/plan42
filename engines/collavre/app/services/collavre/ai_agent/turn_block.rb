# frozen_string_literal: true

module Collavre
  module AiAgent
    # Ends a turn that must not reach its agent: fails the still running task,
    # tells the sender why in the topic (as the agent, in the sender's
    # locale) and raises CancelledError. Shared by prompt-injection screening
    # (Screening::TurnGuard) and pre_dispatch rules (AiAgent::PreDispatch).
    class TurnBlock
      def initialize(task:, agent:, creative:, principal:, execution_generation:)
        @task, @agent, @creative, @principal = task, agent, creative, principal
        @execution_generation = execution_generation
      end

      # +notice+ is called with the sender's locale and returns the message.
      def block!(&notice)
        @task.with_lock do
          raise CancelledError if Orchestration::ExecutionFence.superseded?(@task, @execution_generation)
          raise CancelledError unless @task.status.in?(%w[running delegated])

          @task.update!(status: "failed")
        end
        post_notice(notice)
        raise CancelledError
      end

      private

      # Best effort: the turn is already failed, and a missing notice must not
      # turn a clean block into an unexplained job failure.
      def post_notice(notice)
        return unless @creative && @task.topic_id

        locale = @principal&.locale.presence || I18n.default_locale
        @creative.comments.create!(
          topic_id: @task.topic_id, user: @agent, skip_default_user: true, skip_dispatch: true,
          content: notice.call(locale)
        )
      rescue StandardError => e
        Rails.logger.error("[AiAgent::TurnBlock] notice for task #{@task.id} failed: #{e.class}")
      end
    end
  end
end
