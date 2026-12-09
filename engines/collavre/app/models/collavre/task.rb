module Collavre
  class Task < ApplicationRecord
    self.table_name = "tasks"
    include UsageAttributionTracking
    include TriggerLoopCompletion
    include ReplayLoopCompletion
    include WorkflowCompletion
    include ApprovalGateCleanup
    include AsyncApproval

    # Pauses decided through an approval-gate comment (approve/deny + reason).
    APPROVAL_GATE_KINDS = [ "approval_gate", Screening::PENDING_KIND, AiAgent::PreDispatchApproval::PENDING_KIND ].freeze

    def self.approval_gate_kind?(pending)
      APPROVAL_GATE_KINDS.include?(pending&.dig("kind"))
    end

    belongs_to :agent, class_name: "Collavre::User"
    has_many :task_actions, class_name: "Collavre::TaskAction", dependent: :destroy
    belongs_to :creative, class_name: "Collavre::Creative", optional: true
    # Display only: where the task's most recent CLI Proxy call ran.
    belongs_to :last_agent_gateway, class_name: "Collavre::AgentGateway", optional: true
    has_one :reply_comment, class_name: "Collavre::Comment", foreign_key: :task_id, dependent: :nullify
    # Usage rows are accounting history and outlive the task.
    has_many :located_llm_usages, -> { where.not(agent_gateway_id: nil) },
             class_name: "Collavre::LlmUsage", inverse_of: false

    has_many :task_merged_instructions, dependent: :delete_all
    after_save :sync_merged_instructions, if: :saved_change_to_trigger_event_payload?

    # Where the agent's latest CLI Proxy call for this task ran (nil when none
    # did). Reads the preloaded located_llm_usages, so a list stays N+1-free.
    def execution_location
      ExecutionLocation.latest(located_llm_usages.select { |usage| usage.agent_id == agent_id })
    end

    def sync_merged_instructions
      ids = Array(trigger_event_payload&.fetch("merged_comment_ids", nil)).map(&:to_i).select(&:positive?).uniq
      task_merged_instructions.where.not(comment_id: ids).delete_all
      ids.each { |id| task_merged_instructions.find_or_create_by!(comment_id: id) }
    end

    before_validation :assign_trigger_comment_id
    before_validation :assign_event_causation_id
    validates :name, presence: true

    enum :status, {
      pending: "pending",
      queued: "queued",
      running: "running",
      delegated: "delegated",
      pending_approval: "pending_approval",
      done: "done",
      failed: "failed",
      cancelled: "cancelled",
      escalated: "escalated",
      suspended: "suspended"
    }, default: :pending

    # Why a turn was set aside to be resumed later rather than ended. See
    # Orchestration::TaskResumer, the only writer of the suspension columns.
    SUSPEND_REASONS = %w[agent_offline server_restart gateway_restart quota].freeze

    after_update_commit :check_trigger_loop_completion, if: :trigger_loop_candidate?
    after_update_commit :broadcast_stop_button_removal, if: :became_terminal?
    # Routing profiles list the agent's recent finished work.
    after_update_commit -> { Orchestration::AgentProfile.invalidate!(agent_id) }, if: :became_terminal?
    after_update_commit :refresh_suspension_notices, if: :left_suspension?
    after_update_commit :restore_undelivered_dispatches, if: :ended_without_delivering?

    scope :running_for_topic, ->(topic_id, creative_id = nil) {
      rel = where(topic_id: topic_id, status: %w[running delegated])
      rel = rel.where(creative_id: creative_id) if creative_id
      rel
    }
    scope :queued_for_topic, ->(topic_id, creative_id = nil) {
      rel = where(topic_id: topic_id, status: "queued")
      rel = rel.where(creative_id: creative_id) if creative_id
      rel.order(:created_at)
    }
    # Tasks that hold a topic concurrency slot: running/delegated (executing)
    # plus pending — a task that has been claimed (dequeue_next_for_topic moves a
    # waiter queued -> pending, a retry re-queues to pending, initial dispatch
    # creates pending) but whose AiAgentJob has not started yet — plus
    # pending_approval — a task paused awaiting tool approval that intentionally
    # keeps its resource (AiAgentJob sets should_release = false) and does NOT
    # drain the topic queue (dequeue_next_for_topic only fires on terminal
    # statuses done/failed/cancelled/escalated). Orphan detection must count all
    # of these, otherwise a claimed-but-not-started or approval-paused slot looks
    # free and a second waiter gets promoted into the same slot.
    scope :occupying_topic_slot, ->(topic_id, creative_id = nil) {
      rel = where(topic_id: topic_id, status: %w[running delegated pending pending_approval])
      rel = rel.where(creative_id: creative_id) if creative_id
      rel
    }

    # Of the slot-occupying statuses, these have no live worker to run
    # AiAgentJob's ensure-block drain, so whoever cancels one must release the
    # slot itself.
    HELD_SLOT_WITHOUT_WORKER = %w[pending delegated pending_approval].freeze

    # Work still worth a typing indicator — and the Stop button that only exists
    # inside it: everything occupying_topic_slot counts, plus queued, a waiter
    # not yet promoted. delegated and pending_approval look idle but are not, the
    # job returned holding the slot while it awaits an MCP /reply or a tool
    # approval, and #cancel still accepts both. Kept here rather than in the
    # client so one list decides it.
    #
    # suspended counts too: it is still work the user is waiting on, so Stop and
    # deleting the trigger comment must be able to end it. It does not occupy a
    # slot — TaskResumer released that when it suspended the turn.
    ACTIVE_STATUSES = %w[running delegated pending pending_approval queued suspended].freeze

    # A turn that was waiting on a Claude Channel /reply when it was suspended.
    # The agent may still answer the dispatch it was sent, and that reply is the
    # turn's answer — TaskClaimService claims these rows exactly like delegated
    # ones, so a late reply completes the turn instead of being refused.
    scope :awaiting_reply, -> {
      where(status: "delegated").or(where(status: "suspended", suspended_from: "delegated"))
    }

    def active?
      ACTIVE_STATUSES.include?(status)
    end

    # Cancellation callers often select an active row before waiting on another
    # request's task lock. Reload under that lock so a completed reply cannot be
    # overwritten by a stale running/delegated instance.
    def cancel_if_active!(statuses: ACTIVE_STATUSES, **attributes)
      with_lock do
        next unless status.in?(statuses)

        previous_status = status
        update!(attributes.merge(status: "cancelled"))
        previous_status
      end
    end

    # Check if agent already has an in-flight task triggered by the same comment.
    # Treats "delegated" as in-flight: a Claude Channel task that is waiting on
    # an external MCP reply is still active work — re-dispatching the same
    # comment would produce duplicate replies. "suspended" likewise: it will be
    # resumed to answer the same comment.
    def self.duplicate_running_for_comment?(agent_id, comment_id)
      where(agent_id: agent_id, status: %w[running delegated suspended], trigger_event_name: "comment_created")
        .find_each do |task|
        return true if task.trigger_event_payload&.dig("comment", "id").to_s == comment_id.to_s
      end
      false
    end

    # Replay the after_update_commit callbacks when the status transition was
    # made via an UPDATE that bypassed callbacks (e.g. update_all in an atomic
    # claim flow). The private callback predicates rely on
    # saved_change_to_attribute? which is false outside a save lifecycle, so
    # the callbacks themselves would no-op when called directly. This method
    # is the supported escape hatch for AgentsController#finalize_claimed_task
    # to drive the same side effects (trigger-loop continuation + stop-button
    # broadcast) once the related reply_comment has been persisted.
    def fire_completion_callbacks_after_external_claim
      settle_workflow
      recheck_abandoned_replays
      check_trigger_loop_completion if trigger_loop_completion_eligible?
      return unless terminal_status?

      broadcast_stop_button_removal
      Orchestration::AgentProfile.invalidate!(agent_id)
    end

    # What a persisted row says about whether this turn ever handed anything
    # over — ended_without_delivering? without the transition.
    #
    # Asked twice: by the callback of a status change, and by
    # RestoreDroppedDispatchesJob of a row it finds afterwards. Written once,
    # because a sweep deciding "terminal" where the callback decides this is how
    # a backstop comes to re-answer comments the turn had already answered.
    def ended_undelivered?
      payload = trigger_event_payload
      # Asked first, so that a row carrying both records is read as undelivered.
      # A resumed turn can legitimately carry both: an earlier attempt handed
      # off, while a later one failed before doing so. DeliveryRecord restores
      # that row but subtracts the comment ids the successful attempts carried,
      # leaving only the later attempt's undelivered comments.
      return true if status == "done" && Orchestration::DeliveryRecord.handoff_failed?(payload)

      # An ending is undelivered because the payload never reached the provider,
      # not because of the name of the ending. A turn stopped — or broken — after
      # the handoff has been read by the agent along with everything it
      # swallowed, and the product already shows that turn with its partial
      # reply. Only a turn that got far enough to record the handoff is exempt;
      # everything quieter than that still owes its dispatches back.
      return false if Orchestration::DeliveryRecord.handed_off?(payload)

      status.in?(Orchestration::DeliveryRecord::UNDELIVERED_TERMINAL_STATUSES)
    end

    private

    def assign_trigger_comment_id
      self.trigger_comment_id ||= trigger_event_payload&.dig("comment", "id")
    end

    def assign_event_causation_id
      self.event_causation_id = trigger_event_payload&.dig("event", "causation_id")
    end

    def became_terminal?
      saved_change_to_attribute?("status") && terminal_status?
    end

    # Terminal transitions refresh the notices in broadcast_stop_button_removal.
    def left_suspension?
      saved_change_to_attribute?("status") && attribute_before_last_save("status") == "suspended" &&
        !terminal_status?
    end

    # This turn refused other dispatches on the strength of having read their
    # comments, and then died without answering anything. Those dispatches have
    # to come back — see Orchestration::DeliveryRecord.restore!.
    #
    # Only the status transition is decided here. Whether anything was actually
    # refused is asked inside restore!, off the persisted row: the drop record
    # is written by the refused dispatch in another process, so this object's
    # payload predates it and a check here would read `none` on every turn that
    # dropped something.
    #
    # A status callback rather than a call site: AiAgentJob's rescue and
    # StuckDetector both end a turn this way, and only one of them runs for a
    # process that was killed outright.
    #
    # `done` is an undelivered ending too when the turn recorded that its
    # request never reached the provider: AiClient#chat catches the error and
    # AiAgentJob finishes the task normally, so the status alone cannot say it.
    # Read off this object rather than the row because the flag is written by
    # this turn's own service, in this process, immediately before the status
    # update that fires this callback — unlike DROPPED_KEY, which the refused
    # dispatch writes from another process and restore! therefore re-reads.
    def ended_without_delivering?
      return false unless saved_change_to_attribute?("status")
      return false if ended_while_worker_settles?

      ended_undelivered?
    end

    # A turn ended from another process while its worker is still inside the
    # provider call, whose own account of the handoff does not exist yet.
    #
    # Stop is committed from a web request, and StuckDetector can fail a running
    # row from its recurring job. Both can beat AiAgentService's ensure, which
    # writes whether the payload reached the provider only after the call exits.
    # This callback fires before that evidence exists.
    #
    # So it declines, and the question is asked where the turn settles —
    # AiAgentJob's teardown, once the record is written. Behind that,
    # DeliveryRecord.restore_missed! covers an ending with no live worker to
    # settle anything.
    def ended_while_worker_settles?
      return false unless status_before_last_save == "running"
      return true if status == "cancelled"

      status == "failed" &&
        Orchestration::DeliveryRecord.worker_settling?(trigger_event_payload)
    end

    # Best effort, deliberately: this runs after the turn's own status is
    # committed, so an exception here propagates back into the update! that
    # ended the turn — and AiAgentJob's rescue answers that by writing `failed`
    # over a turn that had in fact finished and answered. The restore is
    # reconstructible from the row it was given, and
    # DeliveryRecord.restore_missed! is what asks again.
    def restore_undelivered_dispatches
      Orchestration::DeliveryRecord.restore!(self)
    rescue StandardError => e
      Rails.logger.error(
        "[Task] Restore failed for task #{id}: #{e.class}: #{e.message} — " \
        "leaving it to the restore sweep"
      )
    end

    def terminal_status?
      status.in?(%w[done cancelled failed])
    end

    def broadcast_stop_button_removal
      refresh_suspension_notices

      # Login cards already omit Stop and have a queued comment replacement.
      # Replacing them again would discard an in-progress authentication form.
      return if trigger_event_payload&.key?("engine_login")

      comment = reply_comment
      return unless comment

      comment.broadcast_replace_to(
        [ comment.creative, :comments ],
        partial: "collavre/comments/comment",
        locals: { comment: comment, streaming: false }
      )
    end

    # Re-render the "⏸️" notices of this turn so their Stop control goes away
    # once the turn is resumed or ended.
    def refresh_suspension_notices
      Comment.where(creative_id: creative_id, topic_id: topic_id,
                    waiting_notice_scope: Comment::SuspensionNotice::SCOPE, waiting_notice_task_id: id)
             .find_each do |notice|
        notice.broadcast_replace_to(
          [ notice.creative, :comments ],
          partial: "collavre/comments/comment",
          locals: { comment: notice, streaming: false }
        )
      end
    end
  end
end
