# frozen_string_literal: true

module Collavre
  module Workflow
    # Runs the post_response hook rules for an agent's finished reply.
    #
    # Rules resolve from the reply's creative contexts like any workflow rule,
    # but a hook does not route: every matching rule runs, in priority order,
    # and none of them changes who answers.
    #
    # A rule must carry a valid HookAuthorization for the creative the agent
    # replied in before its conditions are evaluated, so an unvouched rule
    # never spends the target's judge model. Each (rule, reply) pair is then
    # claimed (HookRun) before its tool runs, so a concurrent or retried job
    # never repeats a side effect, and authorization is checked again right
    # before the tool runs. Outcomes are kept on the HookRun and, when the
    # reply has a task, as a `workflow_hook` action on it.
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
          next unless rule.event_name == EVENT && authorized?(rule)
          next unless conditions.match?(rule.conditions, rule_id: rule.creative_id,
            anchor_id: resolver.anchor_for(rule.creative_id))

          run = HookRun.claim(rule_id: rule.creative_id, comment_id: @comment.id)
          results[rule.creative_id] = execute(rule, run) if run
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

      def execute(rule, run)
        results = authorized?(rule) ? ToolHook.new(rule, context, agent: @comment.user, task: @task).call : [ unauthorized ]
        finish(run, rule, results)
        results
      end

      # Re-read the rule now: an edit, a voided stamp or a revoked admin since
      # the resolver loaded it (or since conditions were evaluated) stops the hook.
      def authorized?(rule)
        creative = Creative.find_by(id: rule.creative_id)
        target = @comment.creative&.effective_origin(Set.new)
        Rule.from(creative) == rule && HookAuthorization.new(creative).permits?(target)
      end

      def unauthorized
        HookResult.skip(I18n.t("collavre.workflow.hooks.unauthorized"))
      end

      def finish(run, rule, results)
        failed = results.any? { |result| result.decision == "error" }
        run.update!(status: failed ? "failed" : "done", result: { results: results.map(&:to_h) })
        record(rule, results, failed)
      rescue StandardError => e
        Rails.logger.error("[Workflow::PostResponseHooks] finish failed rule_id=#{rule.creative_id} error=#{e.class.name}")
      end

      def record(rule, results, failed)
        return unless @task

        @task.task_actions.create!(
          action_type: ACTION_TYPE,
          payload: { rule_id: rule.creative_id, comment_id: @comment.id, event: EVENT, tool: rule.tool&.fetch("name") },
          result: { results: results.map(&:to_h) },
          status: failed ? "failed" : "done"
        )
      end
    end
  end
end
