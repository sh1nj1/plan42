# frozen_string_literal: true

require "test_helper"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Workflow
    class RuleContainersTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper

      test "selects documents whose active subtree holds only rules" do
        only_rules = create_rule_container
        create_workflow_rule(parent: only_rules)
        archived_note = create_rule_container
        create_workflow_rule(parent: archived_note)
        create_workflow_creative(description: "Archived note", parent: archived_note, archived_at: Time.current)
        mixed = create_rule_container
        create_workflow_rule(parent: mixed)
        create_workflow_creative(description: "Note", parent: mixed)
        nested_group = create_rule_container
        group = create_workflow_creative(description: "Group", parent: nested_group)
        create_workflow_rule(parent: group)
        empty = create_rule_container
        archived_rule_only = create_rule_container
        create_workflow_rule(parent: archived_rule_only, archived_at: Time.current)
        rule = create_workflow_rule(parent: only_rules)

        ids = RuleContainers.ids([ only_rules, archived_note, mixed, nested_group, group, empty, archived_rule_only, rule ].map(&:id))

        assert_equal Set[only_rules.id, archived_note.id, group.id], ids
      end

      test "returns an empty set without querying for no ids" do
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          assert_equal Set.new, RuleContainers.ids([ nil ])
        end
        assert_empty queries
      end
    end
  end
end
