# frozen_string_literal: true

module Collavre
  class CommentVersion < ApplicationRecord
    self.table_name = "comment_versions"

    belongs_to :comment, class_name: "Collavre::Comment", counter_cache: true
    belongs_to :review_comment, class_name: "Collavre::Comment", optional: true
    # Set on a revision proposed in an inline thread (see Comment::InlineThread):
    # the version it was written against and the thread reply showing its diff.
    belongs_to :base_version, class_name: "Collavre::CommentVersion", optional: true
    belongs_to :proposal_comment, class_name: "Collavre::Comment", optional: true

    scope :proposals, -> { where.not(proposal_comment_id: nil) }
    # What the version navigator may show and select: every version but a
    # proposal that was not applied — that one is decided in its thread, where
    # rejection and the stale check apply.
    scope :selectable, -> { where(proposal_comment_id: nil).or(where.not(applied_at: nil)) }

    def selectable?
      !proposal? || applied?
    end

    def proposal?
      proposal_comment_id.present?
    end

    def rejected?
      rejected_at.present?
    end

    def applied?
      applied_at.present?
    end

    # The message moved on since this proposal was written: another version
    # was selected, or the base it was diffed against is gone or edited.
    def stale?
      return false if applied?

      comment.selected_version_id != base_version_id || base_version&.content != comment.content
    end

    def proposal_state
      return :applied if applied?
      return :rejected if rejected?

      stale? ? :stale : :pending
    end

    def comment_attributes
      { content: content, agent_run_options: agent_run_options, selected_version_id: id }
    end

    validates :content, presence: true
    validates :version_number, presence: true,
                               uniqueness: { scope: :comment_id },
                               numericality: { only_integer: true, greater_than: 0 }
  end
end
