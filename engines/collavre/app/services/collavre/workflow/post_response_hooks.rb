# frozen_string_literal: true

module Collavre
  module Workflow
    # Runs the post_response hook rules for an agent's finished reply.
    #
    # Rules resolve from the reply's creative contexts like any workflow rule,
    # but a hook does not route: every matching rule runs, in priority order,
    # and none of them changes who answers. Each run is recorded on the reply's
    # task as a `workflow_hook` action with its HookResult, and a recorded
    # (rule, comment) pair is never run again, so a retried job is harmless.
    class PostResponseHooks
      EVENT = "post_response"
      SOURCE = "agent_reply"
      ACTION_TYPE = "workflow_hook"

      # Called once an agent's reply is final. Hooks run in a job so a slow
      # tool or judge never delays the reply.
      def self.enqueue(comment, task: nil)
        return unless comment&.persisted? && comment.user&.ai_user? && !comment.private?

        WorkflowPostResponseJob.perform_later(comment.id, task&.id)
      rescue StandardError => e
        Rails.logger.error("[Workflow::PostResponseHooks] enqueue failed comment_id=#{comment&.id} error=#{e.class.name}")
      end

      def initialize(comment, task: nil)
        @comment = comment
        @task = task
      end

      # Returns { rule_id => [HookResult] } for the rules that ran.
      def call
        resolver = Resolver.new(context)
        return {} if resolver.start_point_ids.empty?

        conditions = Conditions.new({}, context)
        resolver.rules.each_with_object({}) do |rule, results|
          next unless rule.event_name == EVENT && !already_ran?(rule)
          next unless conditions.match?(rule.conditions, rule_id: rule.creative_id,
            anchor_id: resolver.anchor_for(rule.creative_id))

          results[rule.creative_id] = run(rule)
        end
      end

      def context
        @context ||= {
          "event_name" => EVENT,
          "comment" => @comment.dispatch_payload[:comment].deep_stringify_keys
            .merge("topic_id" => @comment.topic_id, "creative_id" => @comment.creative_id),
          "creative" => { "id" => @comment.creative_id, "description" => @comment.creative&.description },
          "topic" => { "id" => @comment.topic_id },
          "agent" => { "id" => @comment.user_id, "name" => @comment.user&.name },
          "task" => ({ "id" => @task.id } if @task),
          SystemEvents::Envelope::KEY => SystemEvents::Envelope.root(EVENT, source: SOURCE).to_h.stringify_keys
        }.compact
      end

      private

      def run(rule)
        results = ToolHook.new(rule, context, agent: @comment.user, task: @task).call
        record(rule, results)
        results
      end

      def already_ran?(rule)
        return false unless @task

        # A task records one action per hook rule, so its hook actions are few.
        @task.task_actions.where(action_type: ACTION_TYPE).any? do |action|
          action.payload.to_h.values_at("rule_id", "comment_id") == [ rule.creative_id, @comment.id ]
        end
      end

      def record(rule, results)
        return unless @task

        failed = results.any? { |result| result.decision == "error" }
        @task.task_actions.create!(
          action_type: ACTION_TYPE,
          payload: { rule_id: rule.creative_id, comment_id: @comment.id, event: EVENT, tool: rule.tool&.fetch("name") },
          result: { results: results.map(&:to_h) },
          status: failed ? "failed" : "done"
        )
      rescue StandardError => e
        Rails.logger.error("[Workflow::PostResponseHooks] record failed rule_id=#{rule.creative_id} error=#{e.class.name}")
      end
    end
  end
end
