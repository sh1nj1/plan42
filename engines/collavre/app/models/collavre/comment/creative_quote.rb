module Collavre
  class Comment < ApplicationRecord
    # A message that quotes a passage of a creative (document mode selection)
    # rather than another chat message. "Review" asks the agent to revise the
    # quoted creative through a draft change set the user approves; "question"
    # asks about the passage and must never write.
    #
    # quoted_comment_id and quoted_creative_id are mutually exclusive — enforced
    # here and by the comments_single_quote_target check constraint.
    module CreativeQuote
      extend ActiveSupport::Concern

      included do
        belongs_to :quoted_creative, class_name: "Collavre::Creative", optional: true

        validate :single_quote_target

        # Messages that must run as their own agent turn and never be folded into,
        # absorb, or be dropped as context of another: a review is bound to the
        # comment it quotes, and a document-mode quote (review or question) is bound
        # to its creative — folding a question would also lose its read-only guard.
        # An inline-thread message is bound to its thread: its reply goes there,
        # and it is answered from the thread's context alone.
        scope :own_turn_messages, -> {
          review_messages.or(where.not(quoted_creative_id: nil)).or(where.not(inline_anchor: nil))
        }

        # Messages answered as a document-quote turn: the quotes themselves
        # and what is posted in the thread of one (#creative_quote_source).
        scope :creative_quote_turns, -> {
          quotes = unscoped.where.not(quoted_creative_id: nil).select(:id)
          where.not(quoted_creative_id: nil).or(where.not(inline_anchor: nil).where(quoted_comment_id: quotes))
        }
      end

      class_methods do
        def own_turn_message_ids(ids)
          ids = Array(ids).compact.map(&:to_i).uniq
          return [] if ids.empty?

          own_turn_messages.where(id: ids).pluck(:id)
        end
      end

      # The document quote this message speaks for: its own, or the one whose
      # thread it was posted in — a thread on a quote carries on about the
      # same passage, so its follow-ups are reviews of and questions about it.
      def creative_quote_source
        return self if quoted_creative_id.present?

        quoted_comment if inline_thread? && quoted_comment&.quoted_creative_id.present?
      end

      def creative_quote?
        creative_quote_source.present?
      end

      def creative_quote_target
        creative_quote_source&.quoted_creative
      end

      def creative_review_message?
        creative_quote? && !review_type_question?
      end

      def creative_question_message?
        creative_quote? && review_type_question?
      end

      private

      def single_quote_target
        return unless quoted_comment_id.present? && quoted_creative_id.present?

        errors.add(:base, I18n.t("collavre.comments.creative_quote.single_target"))
      end
    end
  end
end
