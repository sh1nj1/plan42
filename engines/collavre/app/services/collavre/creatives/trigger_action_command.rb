# frozen_string_literal: true

module Collavre
  module Creatives
    # Executes one trigger UI command after authorizing its target creative.
    class TriggerActionCommand
      ACTIONS = %w[toggle_container start pause resume restart stop].freeze
      CONTROLS = %w[pause resume restart stop].freeze
      PAUSABLE_STATES = LoopState::ACTIVE_STATES
      RESUMABLE_STATES = %w[paused idle stuck awaiting_user].freeze
      RESTARTABLE_STATES = %w[completed max_reached stuck].freeze

      Result = Struct.new(:error, :status, keyword_init: true) do
        def success?
          error.nil?
        end
      end

      # +topic_id+ picks the loop to control; without it the creative's
      # primary loop (see LoopState.primary) is controlled.
      def initialize(creative:, user:, action:, enabled: nil, topic_id: nil)
        @requested_topic_id = topic_id
        control = CONTROLS.include?(action)
        @creative = control ? creative.trigger_loop_control_target(topic: topic_id) : creative
        @user = user
        @action = action
        @enabled = enabled
        # The loop as the command was issued: a control is refused once a
        # later control or turn superseded it.
        @snapshot = LoopState.snapshot(@creative, topic: loop_topic_id) if control
      end

      def call
        return failure(:unprocessable_entity, "collavre.drop_trigger.unknown_action") unless ACTIONS.include?(action)
        return failure(:forbidden, "collavre.creatives.errors.no_permission") unless target.has_permission?(user, :write)

        if %w[resume restart].include?(action) && creative.saved_loop_agent_unavailable?(topic: loop_topic_id)
          return failure(:unprocessable_entity, "collavre.comments.keep_command.agent_not_authorized")
        end

        @transitioned_loop_data = nil
        outcome = send(action)
        outcome.is_a?(Result) ? outcome : Result.new
      end

      private

      attr_reader :creative, :user, :action, :enabled

      def loop_topic_id
        return @loop_topic_id if defined?(@loop_topic_id)

        @loop_topic_id = @requested_topic_id || LoopState.primary_topic_id(creative) ||
          creative.topics.find_by(name: "Drop Trigger")&.id
      end

      def target
        @target ||= action == "toggle_container" ? creative.effective_origin(Set.new) : creative
      end

      def toggle_container
        previous_enabled = nil
        target.with_lock do
          previous_enabled = target.drop_trigger_enabled?
          data = (target.data || {}).deep_dup
          data["trigger"] ||= {}
          data["trigger"]["on_child_enter"] = ActiveModel::Type::Boolean.new.cast(enabled)
          target.update!(data: data)
        end
        notify_missing_agent if !previous_enabled && target.drop_trigger_enabled?
      end

      def start
        parent = creative.parent
        return failure(:unprocessable_entity, "collavre.drop_trigger.not_a_container") unless parent&.drop_trigger_enabled?

        DropTriggerJob.perform_later(parent.id, creative.id)
      end

      def pause
        transition_loop(PAUSABLE_STATES) { |loop_data| loop_data["state"] = "paused" }
      end

      def resume
        transition_loop(RESUMABLE_STATES) { |loop_data| loop_data["state"] = "running" }
      end

      def restart
        transition_loop(RESTARTABLE_STATES) do |loop_data|
          loop_data.merge!("state" => "running", "current_iteration" => 0, "infra_retry_count" => 0)
        end
      end

      # Ends the topic's loop in any state: the run is archived, so later turns
      # and evaluations of it find no loop and stop.
      def stop
        topic_id = loop_topic_id
        Comments::TopicMutation.call(topic_id, creative.id) do
          LoopState.with_lock(creative, topic: topic_id) do
            loop_data = LoopState.read(creative, topic: topic_id)
            LoopState.clear!(creative, topic: topic_id) if loop_data && control_admitted?(loop_data, @snapshot)
          end
        end
      end

      def transition_loop(allowed_states)
        topic_id = loop_topic_id
        Comments::TopicMutation.call(topic_id, creative.id) do
          LoopState.with_lock(creative, topic: topic_id) do
            loop_data = LoopState.read(creative, topic: topic_id)
            return unless loop_data && allowed_states.include?(loop_data["state"])
            next unless control_admitted?(loop_data, @snapshot)

            @transitioned_loop_data = LoopState.update!(creative, topic: topic_id) do |config, run|
              yield config
              advance_control!(run, config)
            end
            post_continue_to_agent if action == "resume"
            post_restart_trigger if action == "restart"
          end
        end
      end

      def advance_control!(run, loop_data)
        loop_data["generation"] = LoopState.next_generation!(run) if loop_data["source"] == "keep"
        LoopState.bump_control_version(loop_data)
      end

      def control_admitted?(current, snapshot)
        return false unless snapshot

        return false unless current.slice("state", "control_version", "source") == snapshot.slice("state", "control_version", "source")

        if snapshot["source"] == "keep" && snapshot["generation"]
          KeepLoop.admit!(creative, topic: loop_topic_id, generation: snapshot["generation"], comment_id: snapshot["current_comment_id"])
        else
          # Drop and legacy controls retain their pre-generation anchor fence.
          keys = %w[start_comment_id current_comment_id trigger_topic_id]
          current.slice(*keys) == snapshot.slice(*keys)
        end
      end

      def post_continue_to_agent
        with_transitioned_loop { post_guarded_continue }
      end

      def with_transitioned_loop
        topic_id = loop_topic_id
        Comments::TopicMutation.call(topic_id, creative.id) do
          LoopState.with_lock(creative, topic: topic_id) do
            next unless LoopState.read(creative, topic: topic_id) == @transitioned_loop_data
            next unless @transitioned_loop_data["state"] == "running"
            if creative.saved_loop_agent_unavailable?(topic: topic_id)
              LoopState.await_user!(creative, topic: topic_id, bump_control: false)
              next
            end

            yield
          end
        end
      end

      def post_guarded_continue
        parent, topic, agent = trigger_context
        return log_missing_context("resume", topic) unless parent && topic && (agent || @transitioned_loop_data["source"] == "keep")

        content = "#{"@#{agent.name}: " if agent}#{I18n.t(
          'collavre.trigger_loop.continue',
          iteration: LoopState.iteration(@transitioned_loop_data),
          max: LoopState.max_iterations(@transitioned_loop_data)
        )}"
        comment = create_trigger_comment(topic, content, skip_dispatch: true)
        scheduled = SystemEvents::Dispatcher.dispatch("comment_created", comment.dispatch_payload,
          source: "comment_callback", records: Orchestration::DispatchRecords.for_comment(comment),
          require_enqueue_ack: creative.keep_loop?(topic: loop_topic_id))
        comment.send(:reconcile_loop_dispatch, scheduled)
        Rails.logger.info("[TriggerAction] resume: posted continue comment #{comment.id} for creative #{creative.id}")
      end

      def post_restart_trigger
        with_transitioned_loop { post_guarded_restart }
      end

      def post_guarded_restart
        parent, topic, agent = trigger_context
        return log_missing_context("restart", topic) unless parent && topic && (agent || @transitioned_loop_data["source"] == "keep")

        content = "#{"@#{agent.name}: " if agent}#{restart_message(parent)}"
        comment = create_trigger_comment(topic, content, skip_dispatch: true)
        scheduled = SystemEvents::Dispatcher.dispatch("comment_created", comment.dispatch_payload,
          source: "trigger_restart", require_enqueue_ack: creative.keep_loop?(topic: loop_topic_id))
        comment.send(:reconcile_loop_dispatch, scheduled)
        Rails.logger.info("[TriggerAction] restart: posted trigger comment #{comment.id}, dispatched to #{scheduled&.size || 0} agents")
      end

      def restart_message(parent)
        # Keep and rule loops restart from their saved goal (a rule's instruction).
        if %w[keep rule].include?(@transitioned_loop_data["source"])
          return [ @transitioned_loop_data["goal"], I18n.t("collavre.trigger_loop.instructions") ].compact.join("\n\n")
        end

        trigger_text = I18n.t(
          "collavre.drop_trigger.child_entered",
          child_description: creative.creative_snippet,
          child_id: creative.id,
          parent_description: parent.creative_snippet
        )
        "#{trigger_text}\n\n#{I18n.t('collavre.trigger_loop.instructions')}"
      end

      def trigger_context
        parent = creative.trigger_loop_context(topic: loop_topic_id)
        topic = creative.topics.find_by(id: loop_topic_id)
        # Keep and rule loops continue with the agent they started with.
        if creative.keep_loop?(topic: loop_topic_id) || creative.rule_loop?(topic: loop_topic_id)
          [ parent, topic, creative.trigger_loop_agent(topic: loop_topic_id) ]
        else
          [ parent, topic, parent&.find_ai_agent(:write, capability: :chat) ]
        end
      end

      def create_trigger_comment(topic, content, skip_dispatch:)
        creative.comments.create!(
          content: content,
          topic_id: topic.id,
          private: false,
          user: user,
          loop_continuation: true, skip_dispatch: skip_dispatch
        )
      end

      def log_missing_context(operation, topic)
        Rails.logger.warn("[TriggerAction] #{operation}: missing topic=#{topic&.id} or agent for creative #{creative.id}")
      end

      def notify_missing_agent
        DropTriggerMissingAgentNotifier.new(creative: target).call
      end

      def failure(status, key)
        Result.new(error: I18n.t(key), status: status)
      end
    end
  end
end
