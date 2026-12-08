# frozen_string_literal: true

module Collavre
  # Identity checks share one contract. Callers hold topic -> creative locks
  # across admission and writes, and separately check their allowed states.
  module KeepLoop
    module_function

    # Approval continuations resume the loop turn whose agent asked for approval.
    CONTINUATION_KEY = "loop_continuation"
    # Marks the asking turn whose completion the continuation now owns.
    CONTINUED_KEY = "loop_continued"
    TURN_EVENTS = %w[comment_created async_approval claude_channel_approval].freeze
    # Events whose task opens a loop turn on its own: a comment, or the first
    # turn of a rule's `run: until_done` loop (child_added, creative_completed,
    # workflow_step_completed).
    LOOP_START_EVENTS = %w[comment_created child_added creative_completed workflow_step_completed github_pr_opened github_pr_closed github_pr_merged].freeze

    def admit!(creative, topic:, generation:, comment_id:)
      config = LoopState.read(creative, topic: topic) || {}
      config["source"] == "keep" && generation.is_a?(Integer) && generation.positive? &&
        config["generation"] == generation && config["current_comment_id"] == comment_id
    end

    def task?(creative, task)
      comment_id = LoopState.current_comment_id(creative, topic: task.topic_id)
      payload = task.trigger_event_payload || {}
      return false unless comment_id && loop_comment_ids(payload).include?(comment_id)

      generation = payload.dig(Orchestration::KeepDispatchRestoration::KEY, comment_id.to_s) ||
        payload.dig("comment", "keep_loop_generation") || payload.dig(CONTINUATION_KEY, "generation")
      admit!(creative, topic: task.topic_id, generation: generation, comment_id: comment_id)
    end

    # Comment turns and approval continuations that inherited a turn's identity.
    def turn?(task)
      task.trigger_event_name.in?(LOOP_START_EVENTS) ||
        (task.trigger_event_name.in?(TURN_EVENTS) && (task.trigger_event_payload || {}).key?(CONTINUATION_KEY))
    end

    def turn_generation(payload)
      payload&.dig("comment", "keep_loop_generation") || payload&.dig(CONTINUATION_KEY, "generation")
    end

    def loop_comment_ids(payload)
      ([ payload.dig("comment", "id"), payload.dig(CONTINUATION_KEY, "comment_id") ] +
        Array(payload[Orchestration::TaskCoalescer::PAYLOAD_KEY]) +
        Array(payload[Orchestration::DeliveryRecord::DROPPED_KEY])).compact.map(&:to_i)
    end

    def with_dispatch(context)
      generation = context&.dig("comment", "keep_loop_generation")
      return yield unless dispatch?(context)

      result = :rejected
      topic_id = context.dig("topic", "id")
      Comments::TopicMutation.call(topic_id, context.dig("creative", "id")) do
        creative = Creative.find_by(id: context.dig("creative", "id"))
        next unless creative

        LoopState.with_lock(creative, topic: topic_id) do
          next unless LoopState.running?(creative, topic: topic_id)
          next unless admit!(creative, topic: topic_id, generation: generation, comment_id: context.dig("comment", "id"))

          result = yield
        end
      end
      result
    end

    # A keep or rule loop turn owns its anchor and its admission fence, so it
    # is never folded into other work nor re-anchored onto a newer comment.
    def fenced_turn?(context)
      dispatch?(context) || Orchestration::RuleTurnAdmission.turn?(context)
    end

    def dispatch?(context)
      return true if context&.fetch("comment", {})&.key?("keep_loop_generation")

      config = LoopState.fetch(context&.dig("creative", "id"), topic: context&.dig("topic", "id"))
      config && config["source"] == "keep" && config["current_comment_id"] == context&.dig("comment", "id")
    end
  end
end
