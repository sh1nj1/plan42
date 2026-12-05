# frozen_string_literal: true

module Collavre
  class Task
    module TriggerLoopCompletion
      extend ActiveSupport::Concern

      included do
        # A settling worker may record delivery after Stop committed its status.
        after_update_commit :release_terminated_keep_turn, if: -> { saved_change_to_status? || saved_change_to_trigger_event_payload? }
      end

      private

      # A terminal turn without usable output cannot produce a completion callback.
      # Keep and rule loops then wait for the user instead of staying running.
      def release_terminated_keep_turn
        return unless recheck_abandonment_candidate?
        return unless creative

        target = creative
        LoopState.with_lock(target, topic: topic_id) do
          config = LoopState.read(target, topic: topic_id)
          next unless %w[keep rule].include?(config&.dig("source")) && config["state"] == "running"
          next unless config["trigger_topic_id"] == topic_id && terminated_keep_turn?(target)
          next if surviving_keep_turn?(target)
          # Restored dispatches have no sibling Task until their queued job starts.
          next if Orchestration::DeliveryRecord.pending_restoration?(self.class.find(id), comment_id: config["current_comment_id"])
          next if Orchestration::KeepQueuedDispatches.pending?(target, config["current_comment_id"], topic: topic_id)

          LoopState.await_user!(target, topic: topic_id)
        end
      end

      def terminated_keep_turn?(target)
        task = self.class.find(id)
        task.send(:recheck_abandonment_candidate?) && target.trigger_loop_task?(task)
      end

      # Coalescing and ambient fan-out may leave another task owning this turn.
      def surviving_keep_turn?(target)
        self.class.where(creative_id: creative_id, topic_id: topic_id, trigger_event_name: KeepLoop::TURN_EVENTS | KeepLoop::LOOP_START_EVENTS)
            .where(status: ACTIVE_STATUSES + Orchestration::DeliveryRecord::RESTORABLE_STATUSES).where.not(id: id).any? do |task|
          task.creative = target
          KeepLoop.turn?(task) && target.trigger_loop_task?(task) && (task.active? || task.send(:owned_loop_check?) ||
            Orchestration::DeliveryRecord.pending_restoration?(task, comment_id: LoopState.current_comment_id(target, topic: topic_id)))
        end
      end

      def owned_loop_check?
        !trigger_event_payload&.dig("keep_check_enqueue_failed") && trigger_loop_completion_eligible?
      end

      def record_loop_check_publication(failed:)
        task = self.class.find(id)
        task.with_lock do
          payload = (task.trigger_event_payload || {}).deep_dup
          payload["keep_check_enqueue_failed"] = failed
          task.update_columns(trigger_event_payload: payload)
        end
      end

      def trigger_loop_candidate?
        return false unless saved_change_to_attribute?("status")

        trigger_loop_completion_eligible?
      end

      # State-only eligibility check (no save-lifecycle dependency).
      # Reused by trigger_loop_candidate? for the callback path and by
      # fire_completion_callbacks_after_external_claim for explicit replay.
      def trigger_loop_completion_eligible?
        return false unless status == "done"
        # Pending and completed replays own completion instead of the login card.
        return false if loop_completion_delegated_to_replay? || unsuccessful_loop_response?
        return false unless completion_owning_turn?
        return false unless creative&.trigger_loop_enabled?(topic: topic_id) && creative.trigger_loop_task?(self)

        # Only trigger loop check for tasks in the loop's trigger topic
        # to avoid cross-topic contamination from unrelated AI conversations
        loop_config = LoopState.read(creative, topic: topic_id)
        return false unless loop_config && loop_config["state"] == "running"

        trigger_topic_id = loop_config["trigger_topic_id"]
        trigger_topic_id.nil? || trigger_topic_id == topic_id
      end

      # A turn handed off to its approval continuation no longer owns completion.
      def completion_owning_turn?
        KeepLoop.turn?(self) && !trigger_event_payload&.dig(KeepLoop::CONTINUED_KEY)
      end

      def check_trigger_loop_completion
        snapshot = LoopState.snapshot(creative, topic: topic_id)
        cooldown = LoopState.cooldown_seconds(snapshot)
        queue = cooldown.positive? ? TriggerLoopCheckJob.set(wait: cooldown.seconds) : TriggerLoopCheckJob
        job = queue.perform_later(id)
        raise ActiveJob::EnqueueError if snapshot&.dig("source") == "keep" && !job
        record_loop_check_publication(failed: false) if snapshot&.dig("source") == "keep"
      rescue StandardError => error
        raise unless snapshot&.dig("source") == "keep"

        recover_loop_check_enqueue
        Rails.logger.error("[Task] Loop check enqueue failed for task #{id}: #{error.class}: #{error.message}")
      end

      # The task is committed. Revalidate its durable identity rather than a
      # possibly stale in-memory creative snapshot.
      def recover_loop_check_enqueue
        Comments::TopicMutation.call(topic_id, creative_id) do
          LoopState.with_lock(creative, topic: topic_id) do
            config = LoopState.read(creative, topic: topic_id)
            next unless creative.keep_loop?(topic: topic_id) && config["state"] == "running" && creative.trigger_loop_task?(self.class.find(id))
            record_loop_check_publication(failed: true)
            next if surviving_keep_turn?(creative) || Orchestration::KeepQueuedDispatches.pending?(creative, config["current_comment_id"], topic: topic_id)

            LoopState.await_user!(creative, topic: topic_id)
          end
        end
      end
    end
  end
end
