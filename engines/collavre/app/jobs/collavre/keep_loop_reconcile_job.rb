# frozen_string_literal: true

module Collavre
  # Callbacks release promptly; this sweep also covers jobs that never reached
  # admission and callbacks lost to a process exit. It never spends an iteration.
  class KeepLoopReconcileJob < ApplicationJob
    queue_as :default
    RECOVERY_KEY = LoopState::RECOVERY

    def perform
      LoopState.each_keep_loop { |creative, topic_id| reconcile(creative, topic_id) }
    end

    private

    def grace
      seconds = SystemSetting.cached_value("keep_loop_reconcile_grace_seconds", 900).to_i
      seconds.positive? ? seconds.seconds : 15.minutes
    end

    def reconcile(creative, topic_id)
      snapshot = LoopState.snapshot(creative, topic: topic_id)
      return unless %w[running pending_verification].include?(snapshot&.dig("state"))

      Comments::TopicMutation.call(topic_id, creative.id) do
        LoopState.with_lock(creative, topic: topic_id) do
          next unless LoopState.read(creative, topic: topic_id) == snapshot

          reconcile_locked(creative, topic_id, snapshot)
        end
      end
    rescue StandardError, NotImplementedError => error
      Rails.logger.error("[KeepLoopReconcileJob] creative=#{creative.id} topic=#{topic_id}: #{error.class}: #{error.message}")
    end

    def reconcile_locked(creative, topic_id, snapshot)
      ownership = Orchestration::KeepLoopOwnership.new(creative, topic: topic_id, grace: grace)
      activity_at = ownership.activity_at
      return LoopState.write_sidecar!(creative, RECOVERY_KEY, nil, topic: topic_id) if ownership.live?

      marker = LoopState.sidecar(creative, RECOVERY_KEY, topic: topic_id)
      marker = { "snapshot" => snapshot, "since" => activity_at.iso8601(6) } unless marker&.dig("snapshot") == snapshot
      if Time.iso8601(marker.fetch("since")) > grace.ago
        return LoopState.write_sidecar!(creative, RECOVERY_KEY, marker, topic: topic_id)
      end

      LoopState.await_user!(creative, topic: topic_id)
      LoopState.write_sidecar!(creative, RECOVERY_KEY, nil, topic: topic_id)
    end
  end
end
