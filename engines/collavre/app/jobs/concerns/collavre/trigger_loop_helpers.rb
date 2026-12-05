# frozen_string_literal: true

module Collavre
  module TriggerLoopHelpers
    extend ActiveSupport::Concern

    class StaleLoopError < StandardError; end

    private

    # The topic whose loop this job evaluates (the task's topic).
    def loop_topic_id
      @loop_topic_id
    end

    def decision_agent(agents, task_agent_id = nil)
      eligible = agents.compact.uniq(&:id)
      native = eligible.select { |agent| agent.supports?(:judge) }
      candidates = native.presence || eligible.select { |agent| agent.supports?(:chat) }
      candidates.find { |agent| agent.id != task_agent_id } || candidates.first
    end

    def decision_capable?(agent, child_creative)
      (agent.supports?(:judge) || agent.supports?(:chat)) &&
        Creatives::PermissionChecker.current_allowed?(child_creative.id, agent, :feedback)
    end

    # Goal plus the context creatives of both parent and child the verifier may read.
    def collect_loop_instructions(child_creative, parent_creative, verifier)
      parts = [ LoopState.goal(child_creative, topic: loop_topic_id) ].compact
      contexts = (parent_creative.context_creatives.to_a + child_creative.context_creatives.to_a).uniq(&:id)
      contexts.each do |ctx|
        next unless Creatives::PermissionChecker.current_allowed?(ctx.id, verifier, :read)

        desc = ctx.description.to_s.strip
        parts << desc if desc.present?
      end

      child_desc = child_creative.description.to_s.strip
      parts << "Task: #{child_desc}" if child_desc.present?

      parts.join("\n\n---\n\n")
    end

    # Attribute evaluator usage without routing internal prompts into the working topic session.
    def decision_client(verifier, task, system_prompt)
      AiClient.new(
        vendor: verifier.llm_vendor, model: verifier.llm_model, system_prompt: system_prompt,
        llm_api_key: verifier.llm_api_key.presence || verifier.creator&.llm_api_key,
        gateway_url: verifier.gateway_url.presence || verifier.creator&.gateway_url,
        context: { user: verifier, usage_source_task: task, evaluation_session_id: SecureRandom.uuid }
      )
    end

    # Resolve the task's current topic while excluding unrelated conversations.
    def trigger_completion_topic(task, loop_config)
      @loop_original_data = loop_config.deep_dup
      @loop_start_comment_id = loop_config["start_comment_id"]
      @loop_generation = loop_config["generation"] if loop_config["source"] == "keep"
      @loop_expected_state = loop_config["state"]
      @loop_control_version = loop_config["control_version"]
      @loop_current_comment_id = loop_config["current_comment_id"]
      return unless task.creative.trigger_loop_task?(task)

      id = loop_config["trigger_topic_id"]
      return if id.present? && id != task.topic_id

      Topic.find_by(id: task.topic_id)
    end

    # Abandonment has no agent result to evaluate, and its card may be gone.
    def finish_abandoned_replay(task, creative, topic)
      return false unless task.trigger_event_payload&.dig("engine_login", "replay_abandoned")
      # Only a turn that can complete this loop supersedes abandonment.
      return true if newer_loop_completion_task?(task, creative, topic)

      update_loop_data(creative, state: "awaiting_user", infra_retry_count: 0)
      notice_topic = topic.creative_id == creative.id ? topic : creative.main_topic
      post_system_notice(creative, notice_topic, I18n.t("collavre.inline_agent_login.replay_abandoned"))
      true
    end

    def newer_loop_completion_task?(task, creative, topic)
      Task.where(creative_id: creative.id, topic_id: topic.id, trigger_event_name: "comment_created")
          .where(status: Task::ACTIVE_STATUSES + [ "done" ])
          .where("created_at > :time OR (created_at = :time AND id > :id)", time: task.created_at, id: task.id)
          .any? do |newer|
        next false unless creative.trigger_loop_task?(newer)

        newer.active? || (!newer.unsuccessful_loop_response? && !newer.trigger_event_payload&.dig("engine_login", "replay_abandoned"))
      end
    end

    # Evaluate only the accepted task's reply, never another same-agent turn.
    def find_last_agent_comment(creative, topic, task)
      comment = creative.comments.find_by(task_id: task.id, topic_id: topic.id, user_id: task.agent_id)
      if !comment && creative.keep_loop?(topic: loop_topic_id) && task.done?
        update_loop_data(creative, state: "awaiting_user", infra_retry_count: 0)
      end
      comment
    end

    # Single method to update loop state — avoids multiple DB writes per Job execution.
    # Only the keys passed in `changes` are updated; others are preserved.
    def update_loop_data(child_creative, **changes)
      LoopState.with_lock(child_creative, topic: loop_topic_id) do
        loop_data = LoopState.update!(child_creative, topic: loop_topic_id, create: true) do |config|
          validate_loop_snapshot!(config, child_creative)
          apply_loop_changes(config, changes)
        end
        @loop_expected_state = loop_data["state"] if defined?(@loop_expected_state)
      end
    end

    def validate_loop_snapshot!(loop_data, creative)
      if defined?(@loop_generation)
        raise StaleLoopError unless KeepLoop.admit!(creative, topic: loop_topic_id, generation: @loop_generation,
                                                              comment_id: @loop_current_comment_id)
      elsif defined?(@loop_start_comment_id) && loop_data["start_comment_id"] != @loop_start_comment_id
        raise StaleLoopError
      end
      if defined?(@loop_expected_state)
        raise StaleLoopError unless loop_data["state"] == @loop_expected_state && loop_data["control_version"] == @loop_control_version
      end

      if !defined?(@loop_generation) && defined?(@loop_current_comment_id) && loop_data["current_comment_id"] != @loop_current_comment_id
        raise StaleLoopError
      end
    end

    def apply_loop_changes(loop_data, changes)
      if loop_data.key?("current_comment_id") && changes[:state] == "running"
        changes[:current_comment_id] = nil
      end
      loop_data["control_version"] = loop_data.fetch("control_version", 0) + 1 if defined?(@loop_expected_state)
      @loop_control_version = loop_data["control_version"]
      changes.each { |key, value| loop_data[key.to_s] = value }
      @loop_current_comment_id = loop_data["current_comment_id"]
    end

    def post_loop_instruction(creative, **attributes)
      Comments::TopicMutation.call(attributes.fetch(:topic_id), creative.id) do
        LoopState.with_lock(creative, topic: attributes.fetch(:topic_id)) do
          loop_data = LoopState.read(creative, topic: loop_topic_id) || {}
          validate_loop_snapshot!(loop_data, creative)
          goal = LoopState.goal(creative, topic: loop_topic_id)
          if creative.keep_loop?(topic: loop_topic_id) && goal.present?
            attributes[:content] = "#{attributes.fetch(:content)}\n\n#{I18n.t('collavre.comments.keep_command.goal_context', goal: goal)}"
          end
          comment = creative.comments.create!(**attributes, loop_continuation: true, skip_dispatch: true)
          agents = SystemEvents::Dispatcher.dispatch("comment_created", LoopState.continuation_payload(comment.dispatch_payload, loop_data),
            source: "comment_callback", require_enqueue_ack: creative.keep_loop?(topic: loop_topic_id))
          comment.send(:reconcile_loop_dispatch, agents)
        end
      end
    rescue StandardError
      restore_retryable_loop_turn(creative)
      raise
    end

    # Comment/task writes rolled back; restore the evaluator's accepted turn too.
    def restore_retryable_loop_turn(creative)
      return unless @loop_original_data

      LoopState.with_lock(creative, topic: loop_topic_id) do
        config = LoopState.read(creative, topic: loop_topic_id) || {}
        validate_loop_snapshot!(config, creative)
        LoopState.replace!(creative, @loop_original_data.merge("control_version" => config.fetch("control_version", 0) + 1),
                           topic: loop_topic_id)
      end
    rescue StaleLoopError
      nil
    end

    def continuation_agent(creative, topic)
      agent = creative.trigger_loop_agent(topic: loop_topic_id)
      if creative.saved_loop_agent_unavailable?(topic: loop_topic_id)
        update_loop_data(creative, state: "awaiting_user")
        post_loop_notice(creative, topic, I18n.t("collavre.comments.keep_command.agent_not_authorized"))
        raise StaleLoopError
      end
      agent
    end

    # A notice about this job's state write is dropped once a later control write supersedes it.
    def post_loop_notice(creative, topic, content)
      Comments::TopicMutation.call(topic.id, creative.id) do
        LoopState.with_lock(creative, topic: topic) do
          validate_loop_snapshot!(LoopState.read(creative, topic: topic) || {}, creative)
          post_system_notice(creative, topic, content)
        end
      end
    rescue StaleLoopError
      nil
    end

    # Post a system notice (no specific user author) in the trigger topic.
    def post_system_notice(creative, topic, content)
      creative.comments.create!(
        content: content,
        topic_id: topic.id,
        private: false,
        skip_default_user: true
      )
    end
  end
end
