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
        "on (required): event name - 'comment_created', 'child_added' or 'workflow_step_completed'. " \
        "handler (required): {type: 'agent'|'human'|'none', agent_ids: [user ids]}; agent with no agent_ids lets " \
        "normal routing pick the responder. " \
        "when (optional conditions): {source: [event sources], author_agent: true|false, body_contains: [strings], " \
        "liquid: 'Liquid condition', scope: 'direct'|'subtree'}. " \
        "topic_name (optional): execution topic name. topic_seed (optional): 'branch_main' to branch it from Main. " \
        "run (optional): {mode: 'once'|'until_done', max: 1-1000, cooldown: 0-3600 seconds}. " \
        "emits (optional): event emitted after the rule settles (not with run.mode until_done). " \
        "Example: {on: 'child_added', handler: {type: 'agent', agent_ids: [12]}, run: {mode: 'until_done', max: 10}}."

      private

      # History snapshots do not carry data.kind or rule settings, so a review
      # draft would silently drop them. Refuse instead of half-applying.
      def type_change_under_review?(creative_type, rule, targets)
        return false if creative_type.nil? && rule.nil?

        Creatives::AiWritePolicy.review_required?(targets)
      end

      def type_review_error(id)
        {
          error: "creative_type and rule cannot be changed where ai_write_policy=review applies; ask a human admin " \
                 "to make this change in the UI",
          id: id
        }
      end

      # Saves rule settings on a Creative already saved as a workflow rule.
      # Returns an error hash, or nil on success.
      # `created` marks a rule saved earlier in the same transaction.
      def save_rule(creative, rule, created: false)
        settings = Workflow::RuleSettings.new(creative, Current.user)
        error = rule_placement_error(creative, settings, created)
        return error if error

        errors = settings.assign(rule)
        return { error: "Invalid rule", details: errors, id: creative.id } if errors.any?
        return { error: "Failed to save rule", details: creative.errors.full_messages, id: creative.id } unless creative.save

        nil
      end

      def rule_placement_error(creative, settings, created)
        unless creative.workflow_rule?
          return { error: "rule requires a workflow_rule Creative; pass creative_type: \"#{RULE_TYPE}\"", id: creative.id }
        end
        unless settings.editable?
          return { error: "This rule cannot be edited: it must be active and sit directly under an ordinary document", id: creative.id }
        end
        { error: "No admin permission on the rule and its parent Creative", id: creative.id } unless settings.manageable?(created: created)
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
