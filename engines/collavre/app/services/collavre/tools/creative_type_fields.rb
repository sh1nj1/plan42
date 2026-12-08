# frozen_string_literal: true

module Collavre
  module Tools
    # The creative_type and rule inputs shared by creative_create_service and
    # creative_update_service. Type changes go through Creatives::TypeTransition
    # and rule settings through Workflow::RuleSettings, the same paths the UI
    # uses, so a tool can never write raw `data`.
    module CreativeTypeFields
      RULE_TYPE = "workflow_rule"

      TYPE_PARAM_DESCRIPTION = "Creative type (stored as data.kind). Any free-form label such as 'project' or 'plan'; " \
        "an empty string clears it. Use 'workflow_rule' to make an automation rule: this needs admin on the Creative " \
        "and on its parent, the parent must be an ordinary document (not the root, an inbox or another rule), and " \
        "the Creative must have no children. 'inbox' cannot be set, and a workflow_rule cannot be changed back."

      RULE_PARAM_DESCRIPTION = "Workflow rule settings. Only for a Creative that is (or is being made) a " \
        "workflow_rule; replaces the whole rule. Keys: " \
        "on (required): event name - 'comment_created', 'child_added', " \
        "'creative_completed' (a Creative with children reached 100% progress), 'workflow_step_completed', " \
        "'github_pr_opened', 'github_pr_closed' (without merge), 'github_pr_merged', " \
        "'post_response' (after an agent reply; every matching rule runs, nothing is routed) or " \
        "'pre_dispatch' (before a turn is handed to an agent; every matching rule runs, the strictest wins). " \
        "handler (required): {type: 'agent'|'human'|'none', agent_ids: [user ids]}; agent with no agent_ids lets " \
        "normal routing pick the responder. post_response takes only {type: 'tool', name: 'tool_name', " \
        "arguments: {param: 'Liquid template'}}; the tool runs as the replying agent, once per body_pattern " \
        "match ({{ match }}); it runs only while the saver is admin of both the rule and the replying " \
        "Creative, and any edit needs that admin to save it again; topic_name, topic_seed, run and emits do not apply. " \
        "pre_dispatch takes only {type: 'block'|'ask', reason: 'Liquid template'} or {type: 'context', " \
        "content: 'Liquid template (required)'}: block stops the turn, ask waits for approval, context adds text " \
        "for the agent; reason is up to 500 characters, content up to 4000; the same saver rules apply. " \
        "when (optional conditions): {source: [event sources], author_agent: true|false, body_contains: [strings], " \
        "body_pattern: 'regular expression', liquid: 'Liquid condition', scope: 'direct'|'subtree', " \
        "judge (post_response and pre_dispatch only): {questions: {name: {type: 'choice', instructions:, options: {A:, B:}}}, " \
        "pass_if: {name: 'A'}}}. " \
        "topic_name (optional): execution topic name. topic_seed (optional): 'branch_main' to branch it from Main. " \
        "run (optional): {mode: 'once'|'until_done', max: 1-1000, cooldown: 0-3600 seconds}. " \
        "emits (optional): event emitted after the rule settles (not with run.mode until_done). " \
        "Example: {on: 'child_added', handler: {type: 'agent', agent_ids: [12]}, run: {mode: 'until_done', max: 10}}. " \
        "Example: {on: 'post_response', when: {body_pattern: 'https://github\\.com/[\\w.-]+/[\\w.-]+/pull/\\d+'}, " \
        "handler: {type: 'tool', name: 'pr_monitor', arguments: {topic_id: '{{ topic.id }}', pr_url: '{{ match }}'}}}."

      private

      # History snapshots do not carry data.kind or rule settings, so a review
      # draft would silently drop them. Refuse instead of half-applying.
      def type_change_under_review?(creative_type, rule, targets)
        return false if creative_type.nil? && rule.nil?

        Creatives::AiWritePolicy.review_required?(targets)
      end

      def type_review_error(id)
        { error: type_error_message(:type_under_review), id: id }
      end

      # Saves rule settings on a Creative already saved as a workflow rule.
      # Returns an error hash, or nil on success.
      # `created` marks a rule saved earlier in the same transaction.
      def save_rule(creative, rule, created: false)
        settings = Workflow::RuleSettings.new(creative, Current.user)
        error = rule_placement_error(creative, settings, created)
        return error if error

        errors = settings.assign(rule)
        return { error: type_error_message(:invalid_rule), details: errors, id: creative.id } if errors.any?
        return { error: type_error_message(:rule_save_failed), details: creative.errors.full_messages, id: creative.id } unless creative.save

        nil
      end

      def rule_placement_error(creative, settings, created)
        unless creative.workflow_rule?
          return { error: type_error_message(:rule_type_required, type: RULE_TYPE), id: creative.id }
        end
        unless settings.editable?
          return { error: type_error_message(:rule_not_editable), id: creative.id }
        end
        { error: type_error_message(:rule_admin_required), id: creative.id } unless settings.manageable?(created: created)
      end

      def type_error_message(key, **options)
        I18n.t("collavre.tools.creative_type_fields.errors.#{key}", **options)
      end

      def type_result(creative)
        result = { creative_type: creative.creative_type }
        return result unless creative.workflow_rule?

        json = Workflow::Editor.new(creative, Current.user).rule_json
        result.merge(rule: json[:rule], rule_valid: json[:valid], rule_errors: json[:errors], rule_warnings: json[:warnings])
      end
    end
  end
end
