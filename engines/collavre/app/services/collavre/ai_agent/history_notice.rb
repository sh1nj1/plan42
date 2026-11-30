# frozen_string_literal: true

module Collavre
  module AiAgent
    # Tracks chat history comments a turn did not deliver, and renders the
    # notice that tells the agent so.
    #
    # Two stages drop history: ChatHistoryWindow, which fits the newest
    # comments into chat_history_size, and PromptBudget, which sheds the oldest
    # remaining entries when the whole prompt is over max_prompt_chars. Both
    # record into this one ledger so the count the agent reads and the count
    # the task log keeps are the same number.
    #
    # The notice is its own message (kind :history_notice) rather than text on
    # the first history entry, so shedding that entry cannot take the notice
    # with it. It is all-or-nothing: a notice cut mid-number ("3 earlier co")
    # misleads more than no notice, so PromptBudget drops it whole instead of
    # truncating it, and the count survives in the task log.
    class HistoryNotice
      KIND = :history_notice
      NO_STATS = { history_omitted: 0, history_truncated: false }.freeze

      def initialize(topic_id:)
        @topic_id = topic_id
        @omitted_ids = []
        @entry_ids = {}.compare_by_identity
        @message = nil
      end

      # Remembers which comment a history entry carries, so an entry PromptBudget
      # sheds later can be counted by id. Kept here rather than as a key on the
      # entry: Orchestration::DeliveryRecord reads :comment_id as a delivery
      # claim, and a partly delivered entry must not carry one.
      def track(entry, comment_id, truncated: false)
        @entry_ids[entry] = comment_id
        @truncated_entry = entry if truncated
        entry
      end

      def omit(comment_ids)
        @omitted_ids.concat(Array(comment_ids))
        refresh_text
      end

      # An entry this ledger never tracked has no id to count; it is skipped
      # rather than guessed at.
      def omit_entry(entry)
        omit(@entry_ids[entry])
      end

      def omitted_count
        @omitted_ids.size
      end

      # Final figures, read after PromptBudget so they count what it shed too.
      # history_truncated is only true when the shortened entry was actually
      # sent; one PromptBudget shed afterwards is counted as omitted instead.
      def stats(messages)
        {
          history_omitted: omitted_count,
          history_truncated: !@truncated_entry.nil? && messages.any? { |m| m.equal?(@truncated_entry) }
        }
      end

      def message
        return if @omitted_ids.empty?

        @message ||= { role: "user", kind: KIND, parts: [ { text: text } ] }
      end

      private

      def refresh_text
        @message[:parts].first[:text] = text if @message
      end

      # max_message_id is the newest omitted id, not "oldest delivered id - 1":
      # history is ordered by created_at, and a comment moved in from another
      # topic can have a larger id than a later-written one. Bounding by the
      # omitted ids themselves keeps every omitted comment inside the range.
      # topic_messages reads a wider scope than this window (it includes
      # private comments the reader may see, and the trigger), so the range can
      # contain comments the agent already has; the wording says so.
      def text
        if @topic_id
          I18n.t("collavre.ai_agent.chat_history.omitted_with_lookup",
                 count: omitted_count, topic_id: @topic_id, max_message_id: @omitted_ids.max)
        else
          I18n.t("collavre.ai_agent.chat_history.omitted", count: omitted_count)
        end
      end
    end
  end
end
