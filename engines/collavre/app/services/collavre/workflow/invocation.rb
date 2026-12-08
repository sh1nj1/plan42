# frozen_string_literal: true

module Collavre
  module Workflow
    # Persist the visible instruction and its dispatch anchor in the admission
    # transaction. Outbox retries reuse this anchor and never repost the message.
    class Invocation
      ADDED_CHILD_LABEL_LENGTH = 100

      def initialize(execution)
        @execution = execution
      end

      def self.usable_topic?(topic, creative_id)
        topic && topic.creative_id == creative_id && !topic.archived? && !topic.history? &&
          topic.session_id.blank? && !(topic.creative.inbox? && topic.name == Creative::SYSTEM_TOPIC_NAME)
      end

      def topic
        @topic ||= begin
          name = @execution.rule_snapshot["topic_name"]&.strip.presence || Creative::MAIN_TOPIC_NAME
          return if name == Creative::HISTORY_TOPIC_NAME
          creative.topics.find_by(name: name) || create_topic(name)
        rescue ActiveRecord::RecordInvalid => error
          creative.topics.find_by(name: name) || raise(error)
        end
      end

      # An until_done rule needs the topic's loop slot. While another loop is
      # active there it would run only once, so admission refuses it instead.
      def loop_busy?
        until_done? && LoopState.active_in?(topic)
      end

      def scheduling_context
        @execution.context.merge("topic" => { "id" => topic.id })
      end

      def persist!(agents:)
        topic.with_lock do
          next unless self.class.usable_topic?(topic, creative.id) && creative.reload.archived_at.nil?
          next if loop_busy?
          comment = creative.comments.create!(topic: topic, user_id: author_id,
            content: instruction_content(agents),
            skip_default_user: true, skip_dispatch: true, skip_create_notifications: true)
          payload = comment.dispatch_payload.deep_stringify_keys
          payload["chat"] = chat_context(comment, agents)
          payload["sender"] = SystemEvents::ContextBuilder.sender_context_for(comment.user)
          @execution.update!(context: @execution.context.merge("invocation" => payload))
          start_loop(comment, agents.first) if until_done?
          comment
        end
      end
      private

      # topic_seed: branch_main seeds a new topic with the Main conversation,
      # as Drop Trigger does. Main itself cannot be branched into.
      def create_topic(name)
        if @execution.rule_snapshot["topic_seed"] == "branch_main" && name != Creative::MAIN_TOPIC_NAME
          return TopicBranchService.branch_main(creative, name: name)
        end

        creative.topics.create!(name: name, user: creative.user)
      end

      # An event without a source comment (child_added) speaks for the owner of
      # the added creative (a linked child's own owner, not its origin's), as
      # Drop Trigger does.
      def author_id
        context = @execution.context
        return context.dig("comment", "user_id") if context.key?("comment")

        context.dig("placement", "user_id") || creative.user_id
      end

      def instruction_content(agents)
        [
          "#{agents.map { |agent| "@#{agent.name}:" }.join(" ")} #{@execution.rule_snapshot.fetch("instruction")}",
          (added_child_line if @execution.context.key?("parent")),
          (completed_line if @execution.context["event_name"] == "creative_completed"),
          (I18n.t("collavre.trigger_loop.instructions") if until_done?)
        ].compact.join("\n\n")
      end

      def added_child_line
        line = I18n.t("collavre.workflow.runtime.child_added", link: markdown_link(creative.effective_origin.description, creative.id))
        placement_stage = placement_stage_line
        placement_stage ? "#{line}\n#{placement_stage}" : line
      end

      def completed_line
        I18n.t("collavre.workflow.runtime.creative_completed", link: markdown_link(creative.description, creative.id))
      end

      # A linked child runs on its origin, whose parent is not the stage it was
      # added to, so the instruction names that stage (its placement parent).
      def placement_stage_line
        return unless @execution.context.key?("placement")

        parent = @execution.context["parent"]
        I18n.t("collavre.workflow.runtime.child_added_stage", link: markdown_link(parent["description"], parent["id"]))
      end

      def markdown_link(description, id)
        label = HtmlText.markdown_label(description, ADDED_CHILD_LABEL_LENGTH)
        "[#{label}](#{Collavre::Engine.routes.url_helpers.creative_path(id)})"
      end

      def until_done?
        @execution.rule_snapshot.dig("run", "mode") == "until_done"
      end

      # run: until_done keeps the first responder working through the loop
      # machinery Drop Trigger uses; its continuations mention the agent
      # explicitly rather than re-entering the rule's chain.
      def start_loop(comment, agent)
        run = @execution.rule_snapshot["run"]
        LoopState.with_lock(creative, topic: topic) do
          LoopState.start_rule!(creative, topic: topic, rule_id: @execution.rule_id, agent_id: agent.id,
            start_comment_id: comment.id, current_comment_id: comment.id, workspace_user_id: loop_principal,
            goal: HtmlText.plain(@execution.rule_snapshot.fetch("instruction")).presence,
            max_iterations: run.fetch("max", LoopState::DEFAULT_MAX_ITERATIONS),
            cooldown_seconds: run.fetch("cooldown", LoopState::DEFAULT_COOLDOWN_SECONDS))
        end
      end

      # Later iterations are authored by the creative's owner, so the human
      # principal the rule first ran for is saved with the loop and carried
      # into every continuation (see LoopState.continuation_payload).
      def loop_principal
        context = @execution.context
        return context["workspace_user_id"] if context.key?("workspace_user_id")

        user = User.find_by(id: author_id)
        user.id if user && !user.ai_user?
      end

      def chat_context(comment, agents)
        mentions = agents.map { |agent| agent.as_json(only: [ :id, :name, :email ]) }
        { "content" => comment.content, "mentioned_users" => mentions, "mentioned_user" => mentions.first }
      end

      def creative
        @creative ||= Creative.find(@execution.chain.creative_id)
      end
    end
  end
end
