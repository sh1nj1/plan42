# frozen_string_literal: true

module Collavre
  class Comment
    module KeepLoop
      extend ActiveSupport::Concern

      included do
        attr_accessor :keep_loop_options, :loop_continuation
        after_create :track_loop_turn, if: :loop_continuation
        after_create :initialize_keep_loop
        before_destroy :clear_deleted_keep_turn
      end

      private

      def clear_deleted_keep_turn
        Comments::TopicMutation.call(topic_id, creative_id) do
          LoopState.with_lock(creative, topic: topic_id) do
            config = LoopState.read(creative, topic: topic_id)
            next unless config && config["source"] == "keep" && config["current_comment_id"] == id

            LoopState.clear!(creative, topic: topic_id)
          end
        end
      end

      # Marks a comment that is the current turn of a keep loop (its
      # generation) or a running rule loop, so job admission can fence it.
      def dispatch_loop_identity
        config = LoopState.read(creative, topic: topic_id)
        { keep_loop_generation: LoopState.keep_turn_generation(config, id),
          Orchestration::RuleTurnAdmission::KEY.to_sym => (true if LoopState.rule_turn?(config, id)) }
      end

      def loop_dispatch_chat
        chat = { content: content }
        config = LoopState.read(creative, topic: topic_id)
        # Keep and rule loops pin their saved agent by id, so a continuation
        # reaches it even when its name does not resolve as a mention.
        if config && %w[keep rule].include?(config["source"]) && config["agent_id"].present? &&
           [ config["start_comment_id"], config["current_comment_id"] ].include?(id)
          chat[:mentioned_users] = [ { id: config["agent_id"] } ]
        end
        chat
      end

      def public_human_loop_reply?
        user_id.present? && !user&.ai_user? && !approval_action? && !self.private?
      end

      def orchestration_topic_blocked?
        (creative.inbox? && inbox_system_topic?) || blocked_keep_reply?
      end

      # A reply to a keep or rule loop awaiting the user resumes that loop's
      # saved agent (TriggerLoopResume), so it is not routed ordinarily too.
      def blocked_keep_reply?
        @keep_reply_dispatch_checked = true
        @blocked_keep_reply_snapshot = nil
        config = LoopState.fetch(creative_id, topic: topic_id)
        @blocked_keep_reply_snapshot = config.deep_dup if config && config["state"] == "awaiting_user"
        config && config["state"] == "awaiting_user" && config["trigger_topic_id"] == topic_id &&
          %w[keep rule].include?(config["source"])
      end

      # Keep and rule loops advance their exact turn to each continuation, so
      # an unrelated conversation in the topic cannot complete the loop.
      def track_loop_turn
        LoopState.with_lock(creative, topic: topic_id) do
          loop_data = LoopState.read(creative, topic: topic_id)
          return unless loop_data && %w[keep rule].include?(loop_data["source"]) && loop_data["state"] == "running"

          LoopState.update!(creative, topic: topic_id) { |config| config["current_comment_id"] = id }
        end
      end

      def dispatch_loop_comment
        agents = SystemEvents::Dispatcher.dispatch("comment_created", dispatch_payload,
          source: "comment_callback", records: Orchestration::DispatchRecords.for_comment(self), require_enqueue_ack: creative.keep_loop?(topic: topic_id))
        reconcile_loop_dispatch(agents)
      rescue StandardError
        reconcile_loop_dispatch([], notify: false)
        raise
      end

      # A keep or rule loop turn that reached no agent (offline, unroutable)
      # hands the loop back to the user instead of running without work.
      def reconcile_loop_dispatch(agents, notify: true)
        return unless creative.keep_loop?(topic: topic_id) || creative.rule_loop?(topic: topic_id)

        LoopState.with_lock(creative, topic: topic_id) do
          loop_data = LoopState.read(creative, topic: topic_id)
          return unless loop_data && %w[keep rule].include?(loop_data["source"]) && loop_data["state"] == "running"
          return unless loop_data["current_comment_id"] == id && agents.blank?

          LoopState.await_user!(creative, topic: topic_id, bump_control: false)
        end
        return unless notify

        creative.comments.create!(content: I18n.t("collavre.comments.keep_command.no_agent"),
                                  topic_id: topic_id, skip_default_user: true)
      end

      def post_loop_resume(iteration, max, snapshot)
        Comments::TopicMutation.call(topic_id, creative.id) do
          LoopState.with_lock(creative, topic: topic_id) do
            next unless LoopState.read(creative, topic: topic_id) == snapshot
            next unless snapshot["state"] == "running"
            if creative.saved_loop_agent_unavailable?(topic: topic_id)
              LoopState.await_user!(creative, topic: topic_id, bump_control: false)
              next
            end

            create_loop_resume(iteration, max)
          end
        end
      end

      def create_loop_resume(iteration, max)
        return unless creative.trigger_loop_enabled?(topic: topic_id)

        agent = creative.trigger_loop_agent(topic: topic_id)
        return unless agent || creative.keep_loop?(topic: topic_id)

        comment = creative.comments.create!(
          content: "#{"@#{agent.name}: " if agent}#{I18n.t(
            'collavre.trigger_loop.user_resumed',
            iteration: iteration,
            max: max
          )}",
          topic_id: topic_id,
          private: false,
          user: creative.user,
          loop_continuation: true, skip_dispatch: true
        )
        payload = LoopState.continuation_payload(comment.dispatch_payload, LoopState.read(creative, topic: topic_id))
        agents = SystemEvents::Dispatcher.dispatch("comment_created", payload,
          source: "comment_callback", records: Orchestration::DispatchRecords.for_comment(comment), require_enqueue_ack: creative.keep_loop?(topic: topic_id))
        comment.send(:reconcile_loop_dispatch, agents)
        comment
      end

      def initialize_keep_loop
        return unless keep_loop_options

        applied = Comments::TopicMutation.call(topic_id, creative_id) { persist_keep_loop }
        return if applied

        errors.add(:topic, I18n.t("collavre.comments.invalid_topic"))
        raise ActiveRecord::RecordInvalid, self
      end

      def persist_keep_loop
        LoopState.with_lock(creative, topic: topic_id) do
          if LoopState.active?(creative, topic: topic_id)
            errors.add(:base, I18n.t("collavre.comments.keep_command.already_running"))
            raise ActiveRecord::RecordInvalid, self
          end

          LoopState.start_keep!(creative, topic: topic_id, start_comment_id: id, current_comment_id: id, **keep_loop_options)
        end
      end
    end
  end
end
