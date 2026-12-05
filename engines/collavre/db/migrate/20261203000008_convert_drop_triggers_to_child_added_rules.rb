# frozen_string_literal: true

# Drop Trigger (`data.trigger.on_child_enter`) becomes a child_added workflow
# rule. For each enabled container P this creates a rule under P that does what
# DropTriggerJob did: when a creative is created in, or moved into, P itself
# (scope direct), an Auto agent (P's writable AI agent) works on it in the
# "Drop Trigger" topic branched from Main, looping until done. The rule is
# linked in P's chat context bar so it applies to P's children, and the flag
# is removed. Disabled flags (false) are removed too.
#
# Idempotent: each container is converted in one transaction, an already
# created rule is reused, and converted containers no longer carry the flag.
# Inboxes and rules cannot hold rules, so their flag is only removed. The down
# direction is a no-op: the rules are ordinary data users may since have edited.
class ConvertDropTriggersToChildAddedRules < ActiveRecord::Migration[8.1]
  TOPIC_NAME = "Drop Trigger"
  INSTRUCTION = "Process the added creative according to the purpose of the stage it was " \
                "added to (its parent creative)."
  RULE = {
    "on" => "child_added",
    "when" => { "scope" => "direct" },
    "handler" => { "type" => "agent", "agent_ids" => [] },
    "run" => { "mode" => "until_done", "max" => 10, "cooldown" => 10 },
    "topic_name" => TOPIC_NAME,
    "topic_seed" => "branch_main"
  }.freeze

  def up
    Collavre::Creative.reset_column_information
    Collavre::Creative.where("data -> 'trigger' IS NOT NULL").find_each do |container|
      trigger = container.data.is_a?(Hash) ? container.data["trigger"] : nil
      next unless trigger.is_a?(Hash) && trigger.key?("on_child_enter")

      Collavre::Creative.transaction { convert(container) }
    end
  end

  def down
    # No-op: see the class comment.
  end

  private

  def convert(container)
    container.lock!
    enabled = container.data.dig("trigger", "on_child_enter") == true
    rule = rule_for(container) if enabled && !container.inbox? && !container.workflow_rule?

    data = container.reload.data.deep_dup
    data["trigger"].delete("on_child_enter")
    data.delete("trigger") if data["trigger"].empty?
    data["context_ids"] = (Array(data["context_ids"]) + [ rule.id ]).uniq if rule
    # Columns only: no callbacks, broadcasts or history for a data conversion.
    container.update_columns(data: data)
  end

  def rule_for(container)
    existing_rule(container) || Collavre::Creative.create!(
      parent: container,
      user_id: container.user_id,
      description: INSTRUCTION,
      data: { "kind" => "workflow_rule", "workflow_rule" => RULE.deep_dup }
    )
  end

  def existing_rule(container)
    container.children.find do |child|
      child.workflow_rule? && child.data["workflow_rule"].is_a?(Hash) &&
        child.data["workflow_rule"].slice(*RULE.keys) == RULE
    end
  end
end
