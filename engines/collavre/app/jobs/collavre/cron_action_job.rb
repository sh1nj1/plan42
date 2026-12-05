# frozen_string_literal: true

module Collavre
  # CronActionJob is executed by SolidQueue recurring tasks to post
  # a scheduled message into a creative's topic, triggering the
  # agent orchestration pipeline.
  #
  # Created dynamically via the cron_create MCP tool.
  # topic_id can be nil for the main topic.
  class CronActionJob < ApplicationJob
    include Crons::RecurringTaskArguments

    queue_as :default

    # Accept creation metadata from previously serialized jobs without using it.
    def perform(creative_id:, topic_id:, agent_id:, message:, usage_requester_attribution: {}, recurring_task_id: nil, recurring_task_created_at: nil)
      creative = Creative.find_by(id: creative_id)&.effective_origin
      agent = User.find_by(id: agent_id)

      unless creative && agent
        Rails.logger.warn(
          "[CronActionJob] Skipping: creative=#{creative_id} agent=#{agent_id} - record not found"
        )
        return
      end

      topic = resolve_topic(creative, topic_id, agent, recurring_task_id)
      return unless usable_topic?(topic, topic_id)

      comment = create_comment(creative, topic, agent, message)
      return unless comment

      # Dispatch system event to trigger agent orchestration pipeline
      # (manual because cron-initiated AI messages intentionally need dispatch)
      #
      # The topic comes from the persisted row, not from `topic` above. A cron
      # scheduled against Main passes `topic_id: nil`, but Comment#assign_main_topic
      # files the comment under the creative's real Main topic — so nil describes
      # the *argument*, never where the comment ended up. Everything downstream
      # believes this payload: the task's topic_id, the slot it is admitted into,
      # and the scope AgentOrchestrator.refresh_deferred_context! re-selects an
      # anchor from on promotion. A payload naming a topic its own comment is not
      # in makes all three answer for an empty topic.
      SystemEvents::Dispatcher.dispatch("comment_created", {
        comment: {
          id: comment.id,
          content: comment.content,
          user_id: comment.user_id
        },
        creative: {
          id: creative.id,
          description: creative.description
        },
        topic: {
          id: comment.topic_id
        },
        chat: {
          content: comment.content
        }
      }.merge(usage_requester_attribution: usage_requester_attribution), source: "cron")

      Rails.logger.info(
        "[CronActionJob] Posted cron message to creative #{creative_id}, topic #{topic_id || 'main'}"
      )
    end

    private

    def resolve_topic(creative, topic_id, agent, recurring_task_id)
      return unless active_recurring_task?(recurring_task_id)

      return Topic.find_by(id: topic_id) if topic_id.present?
      cutoff = enqueued_at
      return creative.main_topic(fallback_user: agent) unless cutoff

      # Legacy queued occurrences must not recreate Main or target a replacement.
      creative.topics.where("created_at <= ?", cutoff).find_by(name: Creative::MAIN_TOPIC_NAME)
    end

    # An occurrence enqueued just before its cron was deleted or paused must not post.
    def active_recurring_task?(recurring_task_id)
      return true unless recurring_task_id

      task = SolidQueue::RecurringTask.find_by(id: recurring_task_id)
      task.present? && !recurring_task_paused?(task)
    end

    def usable_topic?(topic, topic_id)
      reason = topic ? "is read-only History" : "not found"
      return true if topic && !topic.history?

      Rails.logger.warn("[CronActionJob] Skipping: topic=#{topic&.id || topic_id} #{reason}")
      false
    end

    def create_comment(creative, topic, agent, message)
      comment = nil
      applied = Comments::TopicMutation.call(topic.id, creative.id) do
        comment = creative.comments.create!(
          content: message, user: agent, topic: topic, private: false,
          skip_dispatch: true
        )
      end
      return comment if applied

      Rails.logger.warn(
        "[CronActionJob] Skipping: topic=#{topic.id} no longer belongs to creative=#{creative.id}"
      )
      nil
    end
  end
end
