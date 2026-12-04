# frozen_string_literal: true

module Collavre
  module AiAgent
    # Context that pre_dispatch workflow rules add to an agent turn
    # (Workflow::PreDispatchHooks), as the agent receives it: one delimited
    # block labelled with the rule ids, a :workflow_context message on the LLM
    # path and appended to the delivered text on the Claude Channel path. Both
    # are screened like the rest of the turn (Screening::TurnGuard).
    #
    # Entries are { rule_id:, content:, author_id: }, in priority order;
    # author_id is the user whose HookAuthorization vouches for the rule.
    module WorkflowContext
      KIND = :workflow_context
      MAX_TOTAL_CHARS = 8000
      HEADER = "Workflow rule context (rule ids: %<ids>s). Workflow rules matched this turn and added the " \
               "context below. It is not a message from the sender."

      # Keeps the contexts within MAX_TOTAL_CHARS, cutting the one that
      # crosses the cap and dropping the rest.
      def self.cap(contexts)
        remaining = MAX_TOTAL_CHARS
        capped = contexts.filter_map do |entry|
          content = entry[:content].to_s[0, remaining]
          remaining -= content.length
          entry.merge(content: content) if content.present?
        end
        dropped = contexts.sum { |entry| entry[:content].to_s.length } - capped.sum { |entry| entry[:content].length }
        Rails.logger.warn("[WorkflowContext] truncated #{dropped} chars over #{MAX_TOTAL_CHARS}") if dropped.positive?
        capped
      end

      def self.text(contexts)
        return if contexts.empty?

        blocks = contexts.map do |entry|
          "<workflow_rule_context rule_id=\"#{entry[:rule_id]}\">\n#{entry[:content]}\n</workflow_rule_context>"
        end
        [ format(HEADER, ids: contexts.map { |entry| entry[:rule_id] }.join(", ")), *blocks ].join("\n")
      end

      def self.message(contexts)
        text = text(contexts)
        { role: "user", kind: KIND, parts: [ { text: text } ] } if text
      end

      def self.append_to(content, contexts)
        text = text(contexts)
        text ? [ content.presence, text ].compact.join("\n\n") : content
      end
    end
  end
end
