# frozen_string_literal: true

module Collavre
  module AiAgent
    # Suspends a turn whose agent gateway went away mid-request instead of
    # ending it with an "AI Error" reply. The turn keeps its Task row and
    # resumes through Orchestration::TaskResumer once the gateway reports
    # online again; ResumeContext tells the resumed attempt what the user has
    # already seen and which actions already ran.
    module GatewayInterruption
      # Leave the gateway a moment to come back before the first resume
      # attempt. A health probe that sees it online resumes the turn sooner
      # (Orchestration::AgentRecoveryTrigger); the recurring sweep is the
      # backstop.
      RESUME_DELAY = 30.seconds

      def call
        @gateway_execution_generation = Orchestration::ExecutionFence.generation(@task)
        super
      rescue GatewayInterruptedError
        @streamer&.finalize
        suspended = Orchestration::TaskResumer.suspend!(
          @task, reason: "gateway_restart", resume_not_before: RESUME_DELAY.from_now,
                 execution_generation: @gateway_execution_generation
        )
        # Lost the race to a Stop, a reply or a newer execution.
        unless suspended
          release_lost_suspension(@gateway_execution_generation)
          raise CancelledError
        end

        @lifecycle_manager&.broadcast_status("idle")
        raise TaskSuspendedError
      end
    end
  end
end
