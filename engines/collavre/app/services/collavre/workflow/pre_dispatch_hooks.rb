# frozen_string_literal: true

module Collavre
  module Workflow
    # Runs the pre_dispatch hook rules for a turn about to be handed to an
    # agent, and returns what they decided (PreDispatchOutcome).
    #
    # Rules resolve from the turn's creative contexts like any workflow rule
    # and run in priority order. A rule must carry a valid HookAuthorization
    # for that creative before its conditions are evaluated, so an unvouched
    # rule never spends the judge model. The first block ends the evaluation.
    #
    # Rules only judge: they run no tool and change nothing but the turn, and
    # one comment fans out to many agents, so nothing is claimed. Each matched
    # rule is recorded as a `workflow_hook` action on the task. A rule whose
    # reason or content cannot be rendered is recorded as an error and
    # skipped (fail-open); system screening still runs after the rules.
    class PreDispatchHooks
      EVENT = "pre_dispatch"
      SOURCE = "agent_turn"
      ACTION_TYPE = PostResponseHooks::ACTION_TYPE

      def initialize(task:, agent:, context:, creative:)
        @task = task
        @agent = agent
        @trigger = context || {}
        @creative = creative
      end

      def call
        resolver = Resolver.new(context)
        @applicable = resolver.start_point_ids.any?
        return PreDispatchOutcome.allow unless @applicable

        PreDispatchOutcome.from(evaluate(resolver))
      rescue StandardError => e
        Rails.logger.error("[Workflow::PreDispatchHooks] task_id=#{@task.id} error=#{e.class.name}: #{e.message}")
        PreDispatchOutcome.allow
      end

      # Whether any rule could apply to this turn; true until #call has run.
      def applicable? = @applicable != false

      def context
        @context ||= {
          "event_name" => EVENT,
          "comment" => comment_context,
          "creative" => ({ "id" => @creative.id, "description" => @creative.description } if @creative),
          "topic" => { "id" => @task.topic_id },
          "agent" => { "id" => @agent.id, "name" => @agent.name },
          "task" => { "id" => @task.id },
          SystemEvents::Envelope::KEY => SystemEvents::Envelope.root(EVENT, source: SOURCE).to_h.stringify_keys
        }.compact
      end

      # The trigger comment as the rules judged it. An approval of an ask is
      # bound to its digest (AiAgent::PreDispatchApproval).
      def trigger_content = context.dig("comment", "content").to_s
      def content_digest = Digest::SHA256.hexdigest(trigger_content)

      # The coalesced comments as the rules read them. The LLM path renders
      # its trigger from this same snapshot (MessageBuilder), so an absorbed
      # comment edited after it was judged is not what the agent is handed.
      def merged_trigger
        @merged_trigger ||= AiAgent::MergedTriggerComments.new(@trigger, agent: @agent)
      end

      private

      def evaluate(resolver)
        conditions = Conditions.new({}, context)
        resolver.rules.each_with_object([]) do |rule, evaluated|
          next unless rule.event_name == EVENT && authorized?(rule)
          next unless conditions.match?(rule.conditions, rule_id: rule.creative_id,
            anchor_id: resolver.anchor_for(rule.creative_id))

          result = directive_result(rule)
          record(rule, result)
          evaluated << [ rule.creative_id, result ]
          break evaluated if result.decision == "block"
        end
      end

      def authorized?(rule)
        @target = @creative.effective_origin(Set.new) unless defined?(@target)
        HookAuthorization.current?(rule, @target)
      end

      def directive_result(rule)
        reason = render(rule, "reason")
        return HookResult.new(decision: rule.handler_type, reason: reason) unless rule.handler_type == "context"

        HookResult.new(decision: "allow", reason: reason, additional_context: render(rule, "content"))
      rescue StandardError => e
        Rails.logger.error("[Workflow::PreDispatchHooks] rule_id=#{rule.creative_id} error=#{e.class.name}: #{e.message}")
        HookResult.error(e.message)
      end

      def render(rule, key)
        template = rule.directive&.dig(key)
        return if template.blank?

        Liquid::Template.parse(template, error_mode: :strict)
                        .render!(context, strict_variables: true, strict_filters: true)
                        .strip.truncate(Rule::DIRECTIVE_LIMITS.fetch(key)).presence
      end

      # The trigger comment as it is now, like a dispatched comment payload,
      # but with the text the agent is actually handed: both delivery paths
      # send the trigger's content, not the comment re-read, so an edit made
      # after dispatch is never judged (or approved) in place of what is sent.
      # The content also carries everything else both delivery paths put in
      # the trigger (delivered_content): an absorbed comment or a routed
      # source message never runs these hooks itself, so judging the anchor
      # alone would let it through unseen, and editing it would not change
      # the approval digest.
      def comment_context
        trigger_comment = @trigger["comment"]&.deep_stringify_keys
        return unless trigger_comment

        comment = Comment.find_by(id: trigger_comment["id"])
        base = if comment
                 comment.dispatch_payload[:comment].deep_stringify_keys
                        .merge("topic_id" => comment.topic_id, "creative_id" => comment.creative_id)
        else
                 trigger_comment
        end
        base.merge("content" => delivered_content(trigger_comment.fetch("content", base["content"])))
      end

      # Mirrors ClaudeChannelAdapter.trigger_content (and MessageBuilder's
      # trigger): the workflow source message a routed invocation carries,
      # the quoted creative and the coalesced comments all reach the agent,
      # so all of them are judged. A review turn's reviewed message is added
      # the way the LLM trigger adds it (the channel path omits it; judging
      # it there too only makes the hooks stricter). ResumeContext is left
      # out: it is system text that changes when a turn resumes, and would
      # invalidate an approval for content the owner already saw.
      def delivered_content(content)
        anchor = Comment.find_by(id: @trigger.dig("comment", "id"))
        text = SourceMessage.prepend_to(content, @trigger, @agent)
        text = AiAgent::ReviewHandler.prepend_context(text, anchor, @agent)
        text = AiAgent::CreativeQuoteContext.prepend_to(text, anchor)
        text = AiAgent::InlineThreadContext.prepend_to(text, anchor, reviewed_by: @agent)
        blocks = merged_trigger.blocks
        blocks.any? ? (blocks.map(&:text) + [ text.to_s ]).join("\n\n") : text
      end

      def record(rule, result)
        @task.task_actions.create!(
          action_type: ACTION_TYPE,
          payload: { rule_id: rule.creative_id, comment_id: context.dig("comment", "id"), event: EVENT,
                     decision: result.decision, content_digest: content_digest },
          result: result.to_h.except("additional_context"),
          status: result.decision == "error" ? "failed" : "done"
        )
      rescue StandardError => e
        Rails.logger.error("[Workflow::PreDispatchHooks] record failed rule_id=#{rule.creative_id} error=#{e.class.name}")
      end
    end
  end
end
