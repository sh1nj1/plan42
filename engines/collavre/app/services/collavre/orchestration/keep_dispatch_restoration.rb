# frozen_string_literal: true

module Collavre
  module Orchestration
    # A dropped keep dispatch remains tied to the generation that admitted it.
    module KeepDispatchRestoration
      KEY = "dropped_keep_turns"

      private

      def record_keep_drop(payload, task, comment_id, context)
        generation = context&.dig("comment", "keep_loop_generation") || current_keep_generation(task, comment_id)
        return payload unless generation

        turns = (payload[KEY] || {}).merge(comment_id.to_s => generation)
        payload.merge(KEY => turns)
      end

      def current_keep_generation(task, comment_id)
        LoopState.keep_turn_generation(LoopState.fetch(task.creative_id, topic: task.topic_id), comment_id)
      end

      def admit_keep_restore?(creative, generation, context)
        topic_id = context.dig("topic", "id")
        LoopState.running?(creative, topic: topic_id) &&
          KeepLoop.admit!(creative, topic: topic_id, generation: generation, comment_id: context.dig("comment", "id"))
      end

      def with_current_keep_restore(task, context)
        generation = Task.find_by(id: task.id)&.trigger_event_payload&.dig(KEY, context.dig("comment", "id").to_s)
        return yield unless generation

        creative = Creative.find_by(id: task.creative_id)
        return unless creative

        result = nil
        Comments::TopicMutation.call(context.dig("topic", "id"), creative.id) do
          result = LoopState.with_lock(creative, topic: context.dig("topic", "id")) do
            unless admit_keep_restore?(creative, generation, context)
              reject_restore!(task, context.dig("comment", "id"))
              next
            end

            context["comment"] = context.fetch("comment").merge(
              "keep_loop_generation" => generation, "keep_restore_task_id" => task.id
            )
            yield
          end
        end

        result
      end
    end
  end
end
