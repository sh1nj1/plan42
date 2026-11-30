# frozen_string_literal: true

module Collavre
  module AiAgent
    # Picks which of the latest chat_history_limit comments fit in
    # chat_history_size characters.
    #
    # The newest comments are claimed first and handed to the agent in
    # chronological order. Selection stops at the first comment that does not
    # fit rather than skipping it for a smaller, older one: a gap in the middle
    # of a conversation reads as a different conversation. Whatever is left out
    # is recorded on the HistoryNotice instead of being dropped silently.
    #
    # The newest comment alone can be over the budget. Dropping it would leave
    # the agent with no conversation at all, so it is shrunk to the budget the
    # same way MergedTriggerComments shrinks a burst, and marked truncated so
    # MessageBuilder does not tag it as a whole delivery.
    class ChatHistoryWindow
      Pick = Struct.new(:comment, :role, :content, :truncated, keyword_init: true)

      TRUNCATION_SUFFIX = MergedTriggerComments::TRUNCATION_SUFFIX
      SHORT_SUFFIX = "…"

      def initialize(candidates, agent:, budget: agent.chat_history_size_limit)
        @candidates = candidates
        @agent = agent
        @budget = budget.to_i
      end

      # Oldest first, ready to append.
      def picks
        @picks ||= select_newest.reverse
      end

      def omitted_ids
        picked = picks.map { |pick| pick.comment.id }
        @candidates.map(&:id) - picked
      end

      private

      def select_newest
        remaining = @budget
        selected = []

        @candidates.each do |comment|
          content = render(comment)
          if content.length <= remaining
            selected << pick(comment, content, truncated: false)
            remaining -= content.length
          else
            selected << truncated_pick(comment, content, remaining) if selected.empty? && remaining > SHORT_SUFFIX.length
            break
          end
        end

        selected
      end

      # Always marked, so the agent can tell the entry is cut: the full suffix
      # when it fits, a bare ellipsis when it does not. A budget that cannot
      # hold the ellipsis and at least one character of the comment leaves it
      # unpicked, so it is counted as omitted instead of sent unmarked.
      def truncated_pick(comment, content, limit)
        suffix = limit > TRUNCATION_SUFFIX.length ? TRUNCATION_SUFFIX : SHORT_SUFFIX
        pick(comment, content[0, limit - suffix.length] + suffix, truncated: true)
      end

      def pick(comment, content, truncated:)
        Pick.new(comment: comment, role: role(comment), content: content, truncated: truncated)
      end

      def role(comment)
        comment.user_id == @agent.id ? "model" : "user"
      end

      # An agent's own turns go back verbatim; everyone else is labelled with
      # their name, with the agent's own @mention stripped.
      def render(comment)
        content = comment.content.to_s
        return content if role(comment) == "model"

        "[#{comment.user&.name || "unknown"}]: #{MentionParser.strip_self_mention(content, @agent.name)}"
      end
    end
  end
end
