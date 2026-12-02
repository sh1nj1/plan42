# frozen_string_literal: true

module Collavre
  # Callbacks release promptly; this sweep also covers jobs that never reached
  # admission and callbacks lost to a process exit. It never spends an iteration.
  class KeepLoopReconcileJob < ApplicationJob
    queue_as :default
    RECOVERY_KEY = LoopState::RECOVERY

    def perform
      LoopState.keep_creatives.find_each { |creative| reconcile(creative) }
    end

    private

    def grace
      seconds = SystemSetting.cached_value("keep_loop_reconcile_grace_seconds", 900).to_i
      seconds.positive? ? seconds.seconds : 15.minutes
    end

    def reconcile(creative)
      snapshot = LoopState.snapshot(creative)
      return unless %w[running pending_verification].include?(snapshot["state"])

      Comments::TopicMutation.call(snapshot["trigger_topic_id"], creative.id) do
        LoopState.with_lock(creative, topic: snapshot["trigger_topic_id"]) do
          next unless LoopState.read(creative) == snapshot

          reconcile_locked(creative, snapshot)
        end
      end
    rescue StandardError, NotImplementedError => error
      Rails.logger.error("[KeepLoopReconcileJob] creative=#{creative.id}: #{error.class}: #{error.message}")
    end

    def reconcile_locked(creative, snapshot)
      ownership = Orchestration::KeepLoopOwnership.new(creative, grace: grace)
      activity_at = ownership.activity_at
      if ownership.live?
        LoopState.stage_sidecar(creative, RECOVERY_KEY, nil)
      else
        marker = LoopState.sidecar(creative, RECOVERY_KEY)
        marker = { "snapshot" => snapshot, "since" => activity_at.iso8601(6) } unless marker&.dig("snapshot") == snapshot
        LoopState.stage_sidecar(creative, RECOVERY_KEY, marker)
        if Time.iso8601(marker.fetch("since")) <= grace.ago
          snapshot["state"] = "awaiting_user"
          LoopState.bump_control_version(snapshot)
          LoopState.stage(creative, snapshot)
          LoopState.stage_sidecar(creative, RECOVERY_KEY, nil)
        end
      end
      creative.save! if creative.changed?
    end
  end
end
