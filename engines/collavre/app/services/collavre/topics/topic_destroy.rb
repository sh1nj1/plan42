# frozen_string_literal: true

module Collavre
  module Topics
    class TopicDestroy
      def initialize(topic:, source_creative:)
        @mutation = TopicMutation.new(topic: topic, source_creative: source_creative)
      end

      def call
        @mutation.call { |topic| [ topic.id, topic.name ].tap { topic.destroy! } }
      end
    end
  end
end
