# frozen_string_literal: true

module Collavre
  module AiAgent
    # Prompt preamble for a message posted in an inline thread
    # (Comment::InlineThread): the message the thread hangs on and the block
    # it is about. The thread's earlier turns reach the agent as chat history
    # (or, for a Claude Channel agent, through InlineThreadHistory).
    #
    # A review of the agent's own message already carries the message (see
    # ReviewHandler.prepend_context), so it only gets the block to focus on.
    class InlineThreadContext
      MAX_MESSAGE_CHARS = 20_000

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
        parts = [ I18n.t("collavre.ai_agent.inline_thread.context", author: @message.user&.name || "unknown") ]
        parts << "---\n#{@message.content.to_s.first(MAX_MESSAGE_CHARS)}\n---"
        parts << block_note if block.present?
        parts.join("\n\n")
      end

      # Appended to the review instructions: which block the change is about.
      def review_scope
        [ I18n.t("collavre.ai_agent.inline_thread.review_scope"), (block_note if block.present?) ].compact.join("\n\n")
      end

      private

      def block
        @comment.quoted_text.to_s.strip
      end

      def block_note
        I18n.t("collavre.ai_agent.inline_thread.block", block: block)
      end
    end
  end
end
