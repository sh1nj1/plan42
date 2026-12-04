# frozen_string_literal: true

module Collavre
  class Creative
    # Loop helpers. Loops run per topic, so every per-loop question names the
    # topic it is about.
    module TriggerLoop
      extend ActiveSupport::Concern

      included do
        has_many :loop_runs, class_name: "Collavre::LoopRun", dependent: :delete_all
      end

      # The creative a loop control acts on: the origin when the origin runs
      # a keep loop in +topic+ (any live loop when no topic is given).
      def trigger_loop_control_target(topic: nil)
        origin = effective_origin(Set.new)
        keep = topic ? origin.keep_loop?(topic: topic) : LoopState.primary(origin)&.dig("source") == "keep"
        keep ? origin : self
      end

      # The loop shown for this creative: the one in +topic+, or the
      # creative's most relevant live loop.
      def trigger_loop_status(topic: nil)
        target = trigger_loop_control_target(topic: topic)
        topic ? LoopState.read(target, topic: topic) : LoopState.primary(target)
      end

      # Last write to the loop #trigger_loop_status shows (for HTTP caching).
      def trigger_loop_updated_at
        LoopState.primary_updated_at(trigger_loop_control_target)
      end

      def keep_loop?(topic:)
        LoopState.keep?(self, topic: topic)
      end

      def rule_loop?(topic:)
        LoopState.rule?(self, topic: topic)
      end

      # Keep and rule loops continue with the agent they started with.
      def trigger_loop_agent(topic:)
        if keep_loop?(topic: topic) || rule_loop?(topic: topic)
          agent = Collavre.user_class.find_by(id: LoopState.agent_id(self, topic: topic))
          return agent if agent&.supports?(:chat) && Creatives::PermissionChecker.current_allowed?(id, agent, :feedback)
          return nil
        end

        parent&.find_ai_agent(:write, capability: :chat)
      end

      # A keep or rule loop whose saved agent was deleted or lost access waits
      # for the user instead of continuing without an agent.
      def saved_loop_agent_unavailable?(topic:)
        (keep_loop?(topic: topic) || rule_loop?(topic: topic)) &&
          LoopState.agent_id(self, topic: topic).present? && trigger_loop_agent(topic: topic).nil?
      end

      # Whether +task+ is a turn of the loop in the task's topic.
      def trigger_loop_task?(task)
        loop_data = LoopState.read(self, topic: task.topic_id) || {}
        return Collavre::KeepLoop.task?(self, task) if loop_data["source"] == "keep"

        # A rule loop's turns belong to its own agent only.
        return false if loop_data["source"] == "rule" && loop_data["agent_id"].present? && task.agent_id != loop_data["agent_id"]

        if loop_data.key?("current_comment_id")
          ids = Collavre::KeepLoop.loop_comment_ids(task.trigger_event_payload || {})
          return loop_data["current_comment_id"].present? && ids.include?(loop_data["current_comment_id"])
        end

        start_id = loop_data["start_comment_id"]
        !start_id || task.trigger_event_payload&.dig("comment", "id").to_i >= start_id
      end

      # Any live loop in +topic+ keeps going: keep, rule, and Drop Trigger
      # loops started before Drop Trigger became a child_added rule.
      def trigger_loop_enabled?(topic:)
        LoopState.read(self, topic: topic).present?
      end

      # The creative whose purpose frames the loop: the creative itself for keep
      # loops and parentless rule loops, otherwise the parent the looping child
      # was added to.
      def trigger_loop_context(topic:)
        keep_loop?(topic: topic) || parent.nil? ? self : parent
      end
    end
  end
end
