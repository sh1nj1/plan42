module Collavre
  class Comment < ApplicationRecord
    # A conversation attached to one block of a chat message — a list item, a
    # paragraph, a code block, a table row — so questions and revisions about
    # that block stay next to it instead of piling up in the main chat.
    #
    # A thread comment names the message in quoted_comment_id and the block in
    # inline_anchor. The anchor is opaque here: the client derives it from the
    # rendered markdown ("<block path>:<text hash>") and re-finds the block when
    # the message changes — so later comments of a thread may carry a newer
    # anchor than its first. What makes them one thread is inline_root_id, the
    # id of the thread's first comment.
    module InlineThread
      extend ActiveSupport::Concern

      ANCHOR_FORMAT = %r{\A[a-z0-9]+(/[a-z0-9]+)*:[0-9a-f]{8}\z}
      # The anchor of a thread on a message as a whole rather than one block:
      # the conversation a document quote starts (see #inline_reply_attributes).
      MESSAGE_ANCHOR = "message:00000000"
      MAX_ANCHOR_LENGTH = 120

      included do
        scope :main_stream, -> { where(inline_anchor: nil) }
        scope :inline_threads, -> { where.not(inline_anchor: nil) }

        # Before the nullify below: an undecided proposal must not outlive its
        # card as an ordinary, selectable version.
        before_destroy :discard_undecided_proposal
        has_one :proposed_version, class_name: "Collavre::CommentVersion",
                                   foreign_key: :proposal_comment_id, dependent: :nullify
        belongs_to :inline_base_version, class_name: "Collavre::CommentVersion", optional: true

        before_validation :adopt_inline_thread_topic
        validate :inline_thread_must_be_anchored, if: :inline_thread?
        validate :inline_root_must_be_a_thread_of_the_message, on: :create, if: -> { inline_thread? && inline_root_id }
        before_create :enter_inline_thread, if: :inline_thread?
        after_create :root_inline_thread, if: -> { inline_thread? && inline_root_id.nil? }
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

      # The comments of the thread this comment belongs to, itself included.
      def inline_thread_siblings
        Comment.public_only.where(quoted_comment_id: quoted_comment_id, inline_root_id: inline_root_id)
      end

      def message_thread?
        inline_anchor == MESSAGE_ANCHOR
      end

      # A message quoting a passage of a document opens a thread of its own:
      # the answer and everything after it stay under that one message.
      def inline_thread_host?
        quoted_creative_id.present? && inline_threadable?
      end

      # What a reply to this comment inherits so it lands in the same thread —
      # the one it was posted in, or the one a document quote opens on itself
      # (joined by its anchor once it exists). A reply is never itself a
      # review request, whatever it answers.
      def inline_reply_attributes
        if inline_thread?
          { quoted_comment_id: quoted_comment_id, inline_anchor: inline_anchor, inline_root_id: inline_root_id,
            review_type: :question }
        elsif inline_thread_host?
          { quoted_comment_id: id, inline_anchor: MESSAGE_ANCHOR, review_type: :question }
        else
          {}
        end
      end

      # The version this message shows now, recorded as one if it was not yet
      # and selected — so a pending proposal, a later version, is never
      # mistaken for the current one. Call it holding the message's lock.
      def current_version!
        current = selected_version
        current = nil unless current&.content == content
        current ||= comment_versions.create!(content: content, agent_run_options: agent_run_options,
                                             version_number: next_version_number)
        update_columns(selected_version_id: current.id) unless selected_version_id == current.id
        current
      end

      # Re-render the message for everyone watching the chat, threads included.
      def broadcast_refresh_later
        return if private? || !creative

        broadcast_replace_later_to([ creative, :comments ], partial: "collavre/comments/comment")
      end

      private

      def inline_review_of_agent_message?
        inline_thread? && review_message? && quoted_comment&.user&.ai_user?
      end

      # Everything a new thread comment reads to place itself is read under
      # its topic's lock, which the rest of the insert then holds.
      #
      # The topic comes first: an agent's reply (TaskReplyService) holds the
      # topic when it locks the message to file its proposal, and taking the
      # two the other way round here would deadlock with it.
      def enter_inline_thread
        lock_destination_topic
        confirm_message_location
        join_inline_thread_at_anchor if inline_root_id.nil?
        capture_inline_base_version if inline_review_of_agent_message?
      end

      # The message can move between validation and the lock. A move sweeps
      # the threads it finds, so a comment inserted after it into the place
      # the message left would stay behind, out of its own thread's history.
      # A legacy message without a topic has its threads in the main topic.
      def confirm_message_location
        creative, topic = Comment.where(id: quoted_comment_id).pick(:creative_id, :topic_id)
        return if creative == creative_id && [ nil, topic_id ].include?(topic)

        errors.add(:quoted_comment, :invalid)
        throw :abort
      end

      # A revision is judged against the message as it read when the review
      # was asked for — not as it reads once the agent is done, by when an
      # edit made meanwhile would pass for the text the agent revised.
      def capture_inline_base_version
        quoted_comment.with_lock { self.inline_base_version = quoted_comment.current_version! }
      end

      # Posted without naming a thread (two people opening one on the same
      # block at once): join the thread already at that anchor. Looked up
      # under the topic lock — before it, both would find none and each root
      # a thread of its own, splitting what the block shows as one.
      def join_inline_thread_at_anchor
        self.inline_root_id = Comment.inline_threads.where(quoted_comment_id: quoted_comment_id, inline_anchor: inline_anchor)
                                     .minimum(:inline_root_id)
      end

      def root_inline_thread
        update_column(:inline_root_id, id) # rubocop:disable Rails/SkipsModelValidations
      end

      def inline_root_must_be_a_thread_of_the_message
        return if Comment.inline_threads.exists?(quoted_comment_id: quoted_comment_id, inline_root_id: inline_root_id)

        errors.add(:inline_root_id, :invalid)
      end

      def discard_undecided_proposal
        CommentVersion.where(proposal_comment_id: id, applied_at: nil).destroy_all
      end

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
