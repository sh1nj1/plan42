module Collavre
  class Comment < ApplicationRecord
    # A conversation attached to one block of a chat message — a list item, a
    # paragraph, a code block, a table row — so questions and revisions about
    # that block stay next to it instead of piling up in the main chat.
    #
    # A thread comment names the message in quoted_comment_id and the block in
    # inline_anchor. The anchor is opaque here: the client derives it from the
    # rendered markdown ("<block path>:<text hash>") and re-finds the block when
    # the message changes.
    module InlineThread
      extend ActiveSupport::Concern

      ANCHOR_FORMAT = %r{\A[a-z0-9]+(/[a-z0-9]+)*:[0-9a-f]{8}\z}
      MAX_ANCHOR_LENGTH = 120

      included do
        scope :main_stream, -> { where(inline_anchor: nil) }
        scope :inline_threads, -> { where.not(inline_anchor: nil) }

        has_one :proposed_version, class_name: "Collavre::CommentVersion",
                                   foreign_key: :proposal_comment_id, dependent: :nullify

        before_validation :adopt_inline_thread_topic
        validate :inline_thread_must_be_anchored, if: :inline_thread?
      end

      class_methods do
        # The thread comments of each given message, oldest first, in one
        # query: { message id => [comments] }.
        def inline_threads_for(messages, user: nil)
          ids = Array(messages).map(&:id)
          return {} if ids.empty?

          scope = user ? visible_to(user) : public_only
          scope.inline_threads.where(quoted_comment_id: ids)
               .includes(:user, :proposed_version).order(:id).group_by(&:quoted_comment_id)
        end
      end

      def inline_thread?
        inline_anchor.present?
      end

      # Whether blocks of this message can carry threads.
      def inline_threadable?
        user_id.present? && !private? && !inline_thread? && !approval_action?
      end

      def inline_thread_comments
        Comment.public_only.inline_threads.where(quoted_comment_id: id)
               .includes(:user, :proposed_version).order(:id)
      end

      # The other comments of the thread this comment belongs to.
      def inline_thread_siblings
        Comment.public_only.where(quoted_comment_id: quoted_comment_id, inline_anchor: inline_anchor)
      end

      # What a reply to this comment inherits so it lands in the same thread.
      # A reply is never itself a review request, whatever it answers.
      def inline_reply_attributes
        return {} unless inline_thread?

        { quoted_comment_id: quoted_comment_id, inline_anchor: inline_anchor, review_type: :question }
      end

      # Re-render the message for everyone watching the chat, threads included.
      def broadcast_refresh_later
        return if private? || !creative

        broadcast_replace_later_to([ creative, :comments ], partial: "collavre/comments/comment")
      end

      private

      # A thread lives in its message's topic, wherever it was posted from.
      def adopt_inline_thread_topic
        return unless inline_thread? && quoted_comment

        self.topic_id = quoted_comment.topic_id
      end

      def inline_thread_must_be_anchored
        if inline_anchor.length > MAX_ANCHOR_LENGTH || !ANCHOR_FORMAT.match?(inline_anchor)
          errors.add(:inline_anchor, :invalid)
        end
        errors.add(:private, :invalid) if private?

        parent = quoted_comment
        return errors.add(:quoted_comment, :blank) unless parent

        errors.add(:quoted_comment, :invalid) unless parent.creative_id == creative_id && parent.inline_threadable?
      end
    end
  end
end
