# frozen_string_literal: true

module Collavre
  class Creative < ApplicationRecord
    # Raises the rule-only creative_completed event when a creative with
    # children reaches 100% rolled-up progress (from below 100%), such as a
    # PDD deck whose last slide was approved. Leaves never raise it, and a
    # tree without any linked context has no rule to run, so the job is not
    # even enqueued.
    module CompletionEvents
      extend ActiveSupport::Concern

      COMPLETE_PROGRESS = 0.9999

      included do
        after_save :mark_completion_pending, if: :saved_change_to_progress?
        after_commit :enqueue_creative_completed, if: :completion_pending?
      end

      def completed?
        progress.to_f >= COMPLETE_PROGRESS
      end

      # A bulk completion (update_all) skips the callbacks below, so it picks
      # the containers it is about to complete and raises their events after.
      def containers_completing(targets)
        parent_ids = Creative.active.where(parent_id: targets.select(:id)).select(:parent_id)
        targets.where(progress: ...COMPLETE_PROGRESS).where(id: parent_ids).to_a
               .reject { |creative| creative.workflow_rule? || creative.inbox? }
      end

      def enqueue_bulk_completed(containers)
        ActiveRecord.after_all_transactions_commit do
          containers.each { |creative| CreativeCompletedJob.perform_later(creative.id) if creative.send(:contexts_in_ancestry?) }
        end
      end

      private

      def mark_completion_pending
        before, after = saved_change_to_progress
        @completion_pending = before.to_f < COMPLETE_PROGRESS && after.to_f >= COMPLETE_PROGRESS &&
          origin_id.nil? && !workflow_rule? && !inbox? && children.active.exists?
      end

      def completion_pending?
        @completion_pending == true
      end

      def enqueue_creative_completed
        @completion_pending = false
        CreativeCompletedJob.perform_later(id) if contexts_in_ancestry?
      end
    end
  end
end
