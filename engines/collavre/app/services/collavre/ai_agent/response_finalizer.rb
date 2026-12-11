# frozen_string_literal: true

module Collavre
  module AiAgent
    # Handles finalization of AI agent responses:
    # - Review workflow processing
    # - Comment creation/update
    # - Activity log reassociation
    class ResponseFinalizer
      def initialize(task:, agent:, original_comment:, reply_comment:, response_content:)
        @task = task
        @agent = agent
        @original_comment = original_comment
        @reply_comment = reply_comment
        @response_content = response_content
      end

      # Whether the last finalization was a review-flow update (no new comment created)
      attr_reader :review_flow

      # Finalize the response, handling review workflow if applicable
      # Returns the finalized comment or nil
      def finalize
        @review_flow = false
        # If no content, destroy placeholder and return
        if @response_content.blank?
          @reply_comment&.destroy!
          return nil
        end

        review_handler = ReviewHandler.new(@original_comment, @agent)

        finalized = if @reply_comment
          finalize_reply_comment(review_handler)
        elsif @original_comment
          create_reply_comment
        end
        # A review-flow update edits the reviewed comment in place; it is not a new reply.
        Workflow::PostResponseHooks.enqueue(finalized, task: @task) unless @review_flow
        finalized
      end

      private

      def finalize_reply_comment(review_handler)
        if @original_comment&.review_message? && review_handler.propose(@response_content, task: @task, reply_comment: @reply_comment)
          # Inline-thread review: the revision waits in the thread as a proposal
          # the user applies, so the reply stays and carries its diff.
          update_reply_comment
          reassociate_activity_logs(@original_comment, @reply_comment)
          @reply_comment
        elsif @original_comment&.review_message? && review_handler.handle(@response_content, task: @task, agent_run_options: @reply_comment.agent_run_options)
          # Review workflow: update quoted comment in place (no new comment created)
          @review_flow = true
          review_handler.add_completion_reaction
          surviving = @original_comment.quoted_comment
          reassociate_activity_logs(@reply_comment, surviving)
          # Run row survives via ON DELETE SET NULL, so no run-id bookkeeping here.
          @reply_comment.destroy!
          # The visible reply belongs to the latest revision's task.
          surviving.update!(task: @task)
          surviving
        else
          # Normal comment workflow
          update_reply_comment
          reassociate_activity_logs(@original_comment, @reply_comment)
          @reply_comment
        end
      end

      def update_reply_comment
        @reply_comment.content_will_change!
        @reply_comment.update!(content: @response_content)
        @reply_comment.broadcast_update_to(
          [ @reply_comment.creative, :comments ],
          partial: "collavre/comments/comment",
          locals: { comment: @reply_comment, streaming: false }
        )

        log_action("reply_created", { comment_id: @reply_comment.id, content: @response_content })
        @reply_comment.notify_ai_completion
      end

      def create_reply_comment
        reply = nil
        # The fallback insertion must obey the same resend lock as the placeholder.
        Comments::TopicMutation.call(@original_comment.topic_id, @original_comment.creative_id) do
          next unless Comment.exists?(id: @original_comment.id, creative_id: @original_comment.creative_id,
                                      topic_id: @original_comment.topic_id)

          reply = persist_reply_comment
        end
        reply
      end

      def persist_reply_comment
        reply_comment = @original_comment.creative.comments.create!(
          content: @response_content,
          user: @agent,
          topic_id: @original_comment.topic_id,
          task: @task,
          **@original_comment.inline_reply_attributes
        )

        log_action("reply_created", { comment_id: reply_comment.id, content: @response_content })
        reassociate_activity_logs(@original_comment, reply_comment)
        reply_comment
      end

      def reassociate_activity_logs(from_comment, to_comment)
        ActivityLog.where(comment: from_comment, user: @agent)
                   .update_all(comment_id: to_comment.id)
      end

      def log_action(type, payload, result = nil)
        @task.task_actions.create!(
          action_type: type,
          payload: payload,
          result: result,
          status: "done"
        )
      end
    end
  end
end
