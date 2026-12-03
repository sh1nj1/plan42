# frozen_string_literal: true

module Collavre
  class Comment
    # When a human user comments in a trigger topic that is awaiting user
    # input, auto-resume the trigger loop so the agent can continue working.
    module TriggerLoopResume
      extend ActiveSupport::Concern

      included do
        after_create_commit :resume_trigger_loop_if_awaiting, unless: :skip_dispatch
      end

      private

      def resume_trigger_loop_if_awaiting
        return unless trigger_loop_resume_candidate?
        # Lock-free precheck on a fresh read: almost every comment lands on a
        # creative with no loop awaiting this topic, and must not pay for a
        # write transaction + row lock just to find that out.
        return unless trigger_loop_resumable?(LoopState.fetch(creative.id, topic: topic_id))

        # Claim and dispatch roll back together under topic -> creative locks.
        Comments::TopicMutation.call(topic_id, creative.id) do
          progress = claim_awaiting_trigger_loop
          post_loop_resume(*progress) if progress
        end
      rescue StandardError => e
        Rails.logger.error(
          "[Comment#resume_trigger_loop_if_awaiting] Failed for comment #{id}: " \
          "#{e.class} #{e.message}"
        )
      end

      # Human, public, non-approval replies only: private input is absent from
      # agent history, and the approval surface is not a user-resume signal.
      def trigger_loop_resume_candidate?
        public_human_loop_reply? && creative.present?
      end

      # True when this comment's topic has a loop awaiting user input that
      # this comment did not start.
      def trigger_loop_resumable?(loop_data)
        return false unless loop_data.is_a?(Hash) && loop_data["state"] == "awaiting_user"

        id.blank? || loop_data["current_comment_id"] != id
      end

      # Pessimistic lock prevents duplicate resumes from concurrent comments.
      # Returns [iteration, max, snapshot] when this comment moved the loop to
      # running, nil when the re-check under the lock finds it no longer
      # resumable (e.g. a concurrent comment resumed it after the precheck, or
      # the selected keep agent became unavailable).
      def claim_awaiting_trigger_loop
        LoopState.with_lock(creative, topic: topic_id) do
          next unless trigger_loop_resumable?(LoopState.read(creative, topic: topic_id))
          next if creative.saved_loop_agent_unavailable?(topic: topic_id)
          # A public reply already sent through ordinary routing must not also
          # resume a newly blocked keep or rule turn.
          if @keep_reply_dispatch_checked && (creative.keep_loop?(topic: topic_id) || creative.rule_loop?(topic: topic_id))
            next unless LoopState.read(creative, topic: topic_id) == @blocked_keep_reply_snapshot
          end

          loop_cfg = LoopState.update!(creative, topic: topic_id) do |config, run|
            config["generation"] = LoopState.next_generation!(run) if config["source"] == "keep"
            config["state"] = "running"
          end
          [ LoopState.iteration(loop_cfg), LoopState.max_iterations(loop_cfg), loop_cfg.deep_dup ]
        end
      end
    end
  end
end
