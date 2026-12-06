# frozen_string_literal: true

module Collavre
  module AiAgent
    module TopicReferenceHint
      LINK = %r{\(/creatives/\d+\?topic_id=\d+\)}
      HINT = 'Topic links use /creatives/<creative_id>?topic_id=<topic_id>. ' \
        'If you need the linked conversation, call topic_messages with topic_ids set to the topic ID.'

      def self.prepend_to(text, agent)
        return text unless LINK.match?(text) && AgentToolPermission.allowed?("topic_messages", agent: agent)

        "#{HINT}\n\n#{text}"
      end
    end
  end
end
