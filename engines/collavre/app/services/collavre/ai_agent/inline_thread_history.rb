# frozen_string_literal: true

module Collavre
  module AiAgent
    # The earlier turns of an inline thread (Comment::InlineThread), rendered
    # into the trigger for a delivery path that carries no chat history.
    #
    # An LLM agent gets a thread's turns as chat history (MessageBuilder). A
    # Claude Channel agent gets only the trigger text, and the session that
    # answers may not be the one that wrote the earlier replies — so a
    # follow-up like "use the second one you suggested" needs them inline.
    class InlineThreadHistory
      TRUNCATION_SUFFIX = MergedTriggerComments::TRUNCATION_SUFFIX

      def self.prepend_to(text, comment, context, agent:)
        return text unless comment&.inline_thread?

        history = new(comment, context, agent: agent).text
        history ? "#{history}\n\n#{text}" : text
      end

      def initialize(comment, context, agent:)
        @comment = comment
        @context = context
        @agent = agent
      end

      def text
        turns = earlier_turns
        return if turns.empty?

        share = @agent.chat_history_size_limit&.fdiv(turns.size)&.floor
        lines = turns.map { |turn| line(turn, share) }
        "#{I18n.t('collavre.ai_agent.inline_thread.history')}\n#{lines.join("\n\n")}\n---"
      end

      private

      # Newest within the agent's history limit, oldest first — without the
      # trigger and the comments folded into it, which the turn itself carries.
      def earlier_turns
        carried = MergedTriggerComments.new(@context, agent: @agent).comment_ids + [ @comment.id ]
        @comment.inline_thread_siblings.without_approval_action
                .where(id: ...@comment.id).where.not(id: carried).where.not(user_id: nil)
                .includes(:user).order(id: :desc).limit(@agent.chat_history_limit).to_a.reverse
      end

      def line(turn, share)
        body = turn.content.to_s
        body = body[0, [ share - TRUNCATION_SUFFIX.length, 0 ].max] + TRUNCATION_SUFFIX if share && body.length > share
        "[#{turn.user_id == @agent.id ? @agent.name : turn.user.name}]: #{body}"
      end
    end
  end
end
