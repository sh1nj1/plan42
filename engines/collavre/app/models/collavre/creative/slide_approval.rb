# frozen_string_literal: true

module Collavre
  class Creative < ApplicationRecord
    # A PDD slide's progress is its approval (docs/features/pdd.md). Editing an
    # approved slide reopens its review, and every approval change is
    # announced to the slide views of every deck
    # showing the slide, including through links (PddApprovalChannel).
    module SlideApproval
      extend ActiveSupport::Concern

      included do
        before_save :reopen_slide_review, if: :approved_slide_edited?
        after_save :mark_slide_approval_changed
        after_commit :broadcast_slide_approval, if: :slide_approval_changed?
        after_destroy_commit :broadcast_slide_removal, if: :slide?
      end

      # Remembers an explicit progress write, even of the current value, so
      # an edit that also sets the approval keeps it.
      def progress=(value)
        @progress_assigned = true
        super
      end

      # True when a description change would send this slide back to review,
      # so callers can treat that edit as a progress change.
      def slide_review_reopenable?
        slide? && persisted? && progress_in_database.to_f >= CompletionEvents::COMPLETE_PROGRESS &&
          !children.active.exists?
      end

      # A bulk progress write (update_all) skips the callbacks above, so it
      # announces itself to every deck showing a creative of this subtree.
      def announce_subtree_approval
        decks = Pdd::Approval.decks_for_subtree(self)
        ActiveRecord.after_all_transactions_commit do
          decks.each { |deck| PddApprovalChannel.broadcast_to(deck, { approval_changed: true }) }
        end
      end

      private

      # A slide approved at 100% goes back to review (0) when its description
      # changes, unless the same save sets the progress itself. Slides with
      # sub-slides take their progress from them instead.
      def approved_slide_edited?
        will_save_change_to_description? && !@progress_assigned && slide_review_reopenable?
      end

      def reopen_slide_review
        self.progress = 0.0
      end

      # Progress changes, and changes to which slides are leaves: a slide
      # added, moved or (un)archived.
      def mark_slide_approval_changed
        @slide_approval_changed = true if slide? && slide_approval_saved?
        @slide_old_parent_id = parent_id_before_last_save if slide? && saved_change_to_parent_id?
        @progress_assigned = false
      end

      def slide_approval_saved?
        previously_new_record? || saved_change_to_progress? || saved_change_to_parent_id? ||
          saved_change_to_archived_at?
      end

      def slide_approval_changed?
        @slide_approval_changed == true
      end

      def broadcast_slide_approval
        @slide_approval_changed = false
        old_parent_id, @slide_old_parent_id = @slide_old_parent_id, nil
        announce_to_decks(self, old_parent_id && Creative.find_by(id: old_parent_id))
      end

      def broadcast_slide_removal
        announce_to_decks(Creative.find_by(id: parent_id))
      end

      def announce_to_decks(*nodes)
        decks = nodes.compact.flat_map { |node| Pdd::Approval.decks_for(node) }.uniq(&:id)
        decks.each { |deck| PddApprovalChannel.broadcast_to(deck, { approval_changed: true }) }
      end
    end
  end
end
