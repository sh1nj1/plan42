# frozen_string_literal: true

module Collavre
  module Orchestration
    # A queued rule loop turn runs only while its loop still runs with it as
    # the current turn, so Stop (which archives the run) or a later turn
    # prevents it from doing further work. Uses the controls' lock order.
    module RuleTurnAdmission
      KEY = "rule_loop_turn"
      module_function

      def turn?(context)
        context&.dig("comment", KEY).present?
      end

      def call(context)
        result = :rejected
        topic_id = context.dig("topic", "id")
        Comments::TopicMutation.call(topic_id, context.dig("creative", "id")) do
          creative = Creative.find_by(id: context.dig("creative", "id"))
          next unless creative

          LoopState.with_lock(creative, topic: topic_id) do
            result = yield if LoopState.rule_turn?(LoopState.read(creative, topic: topic_id), context.dig("comment", "id"))
          end
        end
        result
      end
    end
  end
end
