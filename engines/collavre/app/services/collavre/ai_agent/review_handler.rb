# frozen_string_literal: true

module Collavre
  module AiAgent
    # Handles AI agent review workflows: eligibility checks,
    # in-place content updates, and completion reactions.
    class ReviewHandler
      def initialize(original_comment, agent)
        @original_comment = original_comment
        @agent = agent
      end

      # Class-level convenience for eligibility checks.
      def self.eligible?(original_comment, agent)
        new(original_comment, agent).eligible?
      end

      # Prepends the review instructions and the reviewed message to `text`
      # when the turn is an eligible review, exactly as the LLM trigger
      # delivers them. Shared by MessageBuilder and the pre_dispatch hooks so
      # the hooks judge (and digest) the same reviewed text the agent gets.
      def self.prepend_context(text, original_comment, agent)
        return text unless eligible?(original_comment, agent)

        parts = [ I18n.t("collavre.ai_agent.review.context") ]
        quoted_body = original_comment.quoted_comment&.content
        parts << "---\nOriginal message:\n#{quoted_body}\n---" if quoted_body.present?
        parts << InlineThreadContext.new(original_comment).review_scope if original_comment.inline_thread?
        "#{parts.join("\n\n")}\n\n#{text}"
      end

      def eligible?
        return false unless @original_comment&.review_message?

        quoted_comment = @original_comment.quoted_comment
        return false unless quoted_comment
        return false unless quoted_comment.user_id == @agent.id
        return false unless quoted_comment.creative_id == @original_comment.creative_id
        return false if quoted_comment.private?
        return false unless quoted_comment.topic_id == @original_comment.topic_id

        true
      end

      # Update the quoted comment with the AI response content.
      # Returns true if the review was handled, false otherwise.
      def handle(response_content, task:, agent_run_options: nil)
        return false unless eligible?

        quoted_comment = @original_comment.quoted_comment

        quoted_comment.with_lock do
          save_versions(quoted_comment, response_content, agent_run_options)
        end

        task.task_actions.create!(
          action_type: "review_updated",
          payload: {
            quoted_comment_id: quoted_comment.id,
            original_comment_id: @original_comment.id,
            content: response_content
          },
          status: "done"
        )

        true
      end

      # Inline-thread review: keep the revision as an unselected version the
      # user applies from the thread, instead of replacing the message at once.
      # Returns true when the response was stored as a proposal.
      def propose(response_content, task:, reply_comment:)
        return false unless @original_comment&.inline_thread? && reply_comment && eligible?

        quoted_comment = @original_comment.quoted_comment
        version = nil
        quoted_comment.with_lock do
          base = base_version_for(quoted_comment)
          version = quoted_comment.comment_versions.create!(
            content: response_content, agent_run_options: reply_comment.agent_run_options,
            version_number: quoted_comment.next_version_number, review_comment: @original_comment,
            base_version: base, proposal_comment: reply_comment
          )
        end
        quoted_comment.broadcast_refresh_later

        task.task_actions.create!(
          action_type: "review_proposed",
          payload: { quoted_comment_id: quoted_comment.id, original_comment_id: @original_comment.id,
                     version_id: version.id },
          status: "done"
        )
        true
      end

      # The version the message currently shows, selected so that a pending
      # proposal — a later version — is never mistaken for the current one.
      private def base_version_for(comment)
        base = comment.selected_version
        base = nil unless base&.content == comment.content
        base ||= comment.comment_versions.create!(
          content: comment.content, agent_run_options: comment.agent_run_options,
          version_number: comment.next_version_number
        )
        comment.update_columns(selected_version_id: base.id) unless comment.selected_version_id == base.id
        base
      end

      private def save_versions(comment, content, run_options)
        if comment.comment_versions.empty?
          comment.comment_versions.create!(
            content: comment.content, agent_run_options: comment.agent_run_options,
            version_number: comment.next_version_number
          )
        end
        version = comment.comment_versions.create!(
          content: content, agent_run_options: run_options,
          version_number: comment.next_version_number, review_comment: @original_comment
        )
        comment.update!(version.comment_attributes)
      end

      # Add a completion reaction emoji to the review comment.
      def add_completion_reaction
        reaction = begin
          CommentReaction.find_or_create_by!(
            comment: @original_comment,
            user: @agent,
            emoji: "✅"
          )
        rescue ActiveRecord::RecordNotUnique
          CommentReaction.find_by(comment: @original_comment, user: @agent, emoji: "✅")
        end

        CommentReaction.broadcast_reaction_update(@original_comment) if reaction
      rescue StandardError => e
        Rails.logger.warn("[AiAgent::ReviewHandler] Failed to add review reaction: #{e.message}")
      end
    end
  end
end
