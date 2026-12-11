# frozen_string_literal: true

module Collavre
  module AiAgent
    # Prompt preamble for a message posted in an inline thread
    # (Comment::InlineThread): the message the thread hangs on, the block it
    # is about and the passage the user selected in it, if any. The thread's
    # earlier turns reach the agent as chat history (or, for an agent that is
    # sent none, through InlineThreadHistory).
    #
    # A review of the agent's own message already carries the message (see
    # ReviewHandler.prepend_context), so it only gets the block to focus on.
    class InlineThreadContext
      MAX_MESSAGE_CHARS = 20_000
      MAX_SELECTION_CHARS = 2_000

      # reviewed_by: the agent whose turn also gets ReviewHandler.prepend_context.
      def self.prepend_to(text, comment, reviewed_by: nil)
        return text unless comment&.inline_thread? && comment.quoted_comment
        return text if reviewed_by && ReviewHandler.eligible?(comment, reviewed_by)

        "#{new(comment).text}\n\n#{text}"
      end

      def initialize(comment)
        @comment = comment
        @message = comment.quoted_comment
      end

      def text
        key = @comment.message_thread? ? "message_context" : "context"
        parts = [ I18n.t("collavre.ai_agent.inline_thread.#{key}", author: @message.user&.name || "unknown") ]
        parts << "---\n#{@message.content.to_s.first(MAX_MESSAGE_CHARS)}\n---"
        parts.concat(focus_notes).join("\n\n")
      end

      # Appended to the review instructions: which block the change is about.
      def review_scope
        [ I18n.t("collavre.ai_agent.inline_thread.review_scope"), *focus_notes ].join("\n\n")
      end

      private

      def focus_notes
        [ (I18n.t("collavre.ai_agent.inline_thread.block", block: block) if block.present?),
          (I18n.t("collavre.ai_agent.inline_thread.selection", selection: selection) if selection.present?) ].compact
      end

      def block
        @comment.quoted_text.to_s.strip
      end

      # The passage the user selected to start this message (its quote anchor).
      def selection
        Array(@comment.quote_anchors).first&.fetch("text", nil).to_s.strip.first(MAX_SELECTION_CHARS)
      end
    end
  end
end
