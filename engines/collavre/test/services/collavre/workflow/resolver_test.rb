# frozen_string_literal: true

require "test_helper"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Workflow
    class ResolverTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper

      LEVEL_QUERY = "WITH frontier"

      test "walks each start point depth-first in pre-order, start points in context bar order" do
        first = create_rule_container(description: "First")
        group = create_workflow_creative(description: "Group", parent: first, sequence: 1)
        first_late = create_workflow_rule(parent: first, sequence: 2, description: "First late")
        group_b = create_workflow_rule(parent: group, sequence: 2, description: "Group B")
        group_a = create_workflow_rule(parent: group, sequence: 1, description: "Group A")
        first_early = create_workflow_rule(parent: first, sequence: 0, description: "First early")
        deep = create_workflow_creative(description: "Deep", parent: group, sequence: 0)
        deep_rule = create_workflow_rule(parent: deep, description: "Deep rule")
        second = create_rule_container(description: "Second")
        second_rule = create_workflow_rule(parent: second)

        resolver = Resolver.new(context_for(target_with_context(first, second)))

        assert_equal [ first.id, second.id ], resolver.start_point_ids
        assert_equal [ first_early.id, deep_rule.id, group_a.id, group_b.id, first_late.id, second_rule.id ],
                     resolver.rules.map(&:creative_id)
      end

      test "reports, per rule, the creative that linked its context directly" do
        inherited, own = Array.new(2) { |index| create_rule_container(description: "Container #{index}") }
        inherited_rule = create_workflow_rule(parent: inherited)
        own_rule = create_workflow_rule(parent: own)
        linked_rule = create_workflow_rule(parent: own, sequence: 5)
        grandparent = create_workflow_creative(description: "Grandparent", data: { "context_ids" => [ inherited.id ] })
        parent = create_workflow_creative(description: "Parent", parent: grandparent,
          data: { "context_ids" => [ own.id, linked_rule.id ] })
        target = create_workflow_creative(description: "Target", parent:)

        resolver = Resolver.new(context_for(target))

        assert_equal [ inherited_rule.id, own_rule.id, linked_rule.id ], resolver.rules.map(&:creative_id)
        assert_equal grandparent.id, resolver.anchor_for(inherited_rule.id)
        assert_equal parent.id, resolver.anchor_for(own_rule.id)
        assert_equal parent.id, resolver.anchor_for(linked_rule.id)
        assert_nil resolver.anchor_for(target.id)
      end

      test "rules under a system context apply first and anchor at the creative that registered it" do
        system = create_rule_container(description: "PDD template")
        system_rule = create_workflow_rule(parent: system)
        own = create_rule_container(description: "Own")
        own_rule = create_workflow_rule(parent: own)
        deck = create_workflow_creative(description: "Deck",
          data: { "context_ids" => [ own.id ], "system_context_ids" => [ system.id ] })
        slide = create_workflow_creative(description: "Slide", parent: deck)

        resolver = Resolver.new(context_for(slide))

        assert_equal [ system.id, own.id ], resolver.start_point_ids
        assert_equal [ system_rule.id, own_rule.id ], resolver.rules.map(&:creative_id)
        assert_equal deck.id, resolver.anchor_for(system_rule.id)

        slide.update!(data: { "disabled_context_ids" => [ system.id ] })
        assert_equal [ own_rule.id ], Resolver.new(context_for(slide)).rules.map(&:creative_id)
      end

      test "orders same-sequence siblings by id" do
        container = create_rule_container
        rules = Array.new(3) { create_workflow_rule(parent: container, sequence: 0) }

        assert_equal rules.map(&:id), Resolver.new(context_for(target_with_context(container))).rules.map(&:creative_id)
      end

      test "follows the context bar order: inherited contexts first, own contexts by their saved order" do
        inherited = create_rule_container(description: "Inherited")
        own_first, own_second = Array.new(2) { |index| create_rule_container(description: "Own #{index}") }
        rules = [ inherited, own_first, own_second ].map { |container| create_workflow_rule(parent: container) }
        parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ inherited.id ] })
        target = create_workflow_creative(description: "Target", parent:, data: {
          "context_ids" => [ own_first.id, own_second.id ], "context_order" => [ own_second.id, inherited.id, own_first.id ]
        })

        resolver = Resolver.new(context_for(target))

        assert_equal target.ordered_context_ids, resolver.start_point_ids
        assert_equal [ own_second.id, inherited.id, own_first.id ], resolver.start_point_ids
        assert_equal [ rules[2], rules[0], rules[1] ].map(&:id), resolver.rules.map(&:creative_id)
      end

      test "a rule start point contributes just that rule" do
        container = create_rule_container
        early = create_workflow_rule(parent: container, sequence: 0)
        late = create_workflow_rule(parent: container, sequence: 1)

        resolver = Resolver.new(context_for(target_with_context(late, container)))

        assert_equal [ late.id, early.id ], resolver.rules.map(&:creative_id)
      end

      test "does not descend below rule nodes" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container)
        note = create_workflow_creative(description: "Rule note", parent: rule)
        create_workflow_rule(parent: note)
        create_workflow_rule(parent: rule)

        resolver = Resolver.new(context_for(target_with_context(container, rule)))

        assert_equal [ rule.id ], resolver.rules.map(&:creative_id)
      end

      test "counts a rule reached from several start points once, at its first position" do
        outer = create_rule_container(description: "Outer")
        inner = create_workflow_creative(description: "Inner", parent: outer, sequence: 1)
        outer_rule = create_workflow_rule(parent: outer, sequence: 0)
        inner_rule = create_workflow_rule(parent: inner)
        other = create_rule_container(description: "Other")
        other_rule = create_workflow_rule(parent: other)

        resolver = Resolver.new(context_for(target_with_context(inner, other, outer, inner_rule)))

        assert_equal [ inner_rule.id, other_rule.id, outer_rule.id ], resolver.rules.map(&:creative_id)
      end

      test "excludes disabled entries, the creative itself and its origin" do
        kept = create_rule_container(description: "Kept")
        disabled = create_rule_container(description: "Disabled")
        kept_rule = create_workflow_rule(parent: kept)
        create_workflow_rule(parent: disabled)
        target = create_workflow_creative(description: "Target")
        create_workflow_rule(parent: target)
        target.update!(data: {
          "context_ids" => [ target.id, disabled.id, kept.id ], "disabled_context_ids" => [ disabled.id ]
        })
        linked = create_workflow_creative(description: "Linked target", origin: target)

        [ target, linked ].each do |creative|
          resolver = Resolver.new(context_for(creative))
          assert_equal [ kept.id ], resolver.start_point_ids
          assert_equal [ kept_rule.id ], resolver.rules.map(&:creative_id)
        end
      end

      test "child_added resolves a linked creative's contexts from where it is placed" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container)
        stage = create_workflow_creative(description: "Stage", data: { "context_ids" => [ container.id ] })
        origin = create_workflow_creative(description: "Origin elsewhere")
        link = create_workflow_creative(description: "Link", parent: stage, origin:)

        assert_empty Resolver.new(context_for(link)).rules
        assert_empty Resolver.new(context_for(origin).merge("parent" => { "id" => stage.id })).rules
        resolver = Resolver.new(context_for(origin).merge("parent" => { "id" => stage.id }, "placement" => { "id" => link.id }))
        assert_equal [ rule.id ], resolver.rules.map(&:creative_id)
        assert_equal stage.id, resolver.anchor_for(rule.id)
      end

      test "a disabled inherited entry turns its rules off for that item only" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container)
        parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ container.id ] })
        enabled = create_workflow_creative(description: "Enabled", parent:)
        disabled = create_workflow_creative(description: "Disabled", parent:,
                                            data: { "disabled_context_ids" => [ container.id ] })
        below_disabled = create_workflow_creative(description: "Below disabled", parent: disabled)

        assert_equal [ rule.id ], Resolver.new(context_for(enabled)).rules.map(&:creative_id)
        assert_empty Resolver.new(context_for(disabled)).rules
        assert_empty Resolver.new(context_for(below_disabled)).rules
      end

      test "resolves linked and chained start points to their effective origin" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container)
        shared = container.create_linked_creative_for_user(users(:two))
        chained = create_workflow_creative(description: "Chained link", origin: shared)
        create_workflow_rule(parent: chained)

        resolver = Resolver.new(context_for(target_with_context(chained, shared, container)))

        assert_equal [ container.id ], resolver.start_point_ids
        assert_equal [ rule.id ], resolver.rules.map(&:creative_id)
      end

      test "a linked rule start point resolves to the origin rule" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container)
        link = create_workflow_creative(description: "Rule link", origin: rule)

        assert_equal [ rule.id ], Resolver.new(context_for(target_with_context(link))).rules.map(&:creative_id)
      end

      test "does not follow links inside a subtree" do
        elsewhere = create_rule_container(description: "Elsewhere")
        create_workflow_rule(parent: elsewhere)
        container = create_rule_container
        create_workflow_creative(description: "Link to elsewhere", parent: container, origin: elsewhere)

        assert_empty Resolver.new(context_for(target_with_context(container))).rules
      end

      test "skips archived start points, archived links and archived subtrees" do
        archived = create_rule_container(archived_at: Time.current)
        create_workflow_rule(parent: archived)
        linked_origin = create_rule_container
        create_workflow_rule(parent: linked_origin)
        archived_link = linked_origin.create_linked_creative_for_user(users(:two))
        archived_link.update!(archived_at: Time.current)
        container = create_rule_container
        kept = create_workflow_rule(parent: container, sequence: 0)
        create_workflow_rule(parent: container, sequence: 1, archived_at: Time.current)
        hidden_group = create_workflow_creative(description: "Archived group", parent: container, sequence: 2)
        create_workflow_rule(parent: hidden_group)
        hidden_group.update_column(:archived_at, Time.current)

        resolver = Resolver.new(context_for(target_with_context(archived, archived_link, container)))

        assert_equal [ container.id ], resolver.start_point_ids
        assert_equal [ kept.id ], resolver.rules.map(&:creative_id)
      end

      test "follows current parent pointers when subtree closure rows are stale" do
        container = create_rule_container(description: "Container")
        elsewhere = create_rule_container(description: "Elsewhere")
        moved = create_workflow_rule(parent: container, sequence: 0)
        kept = create_workflow_rule(parent: container, sequence: 1)
        moved.update_column(:parent_id, elsewhere.id)

        assert_equal [ kept.id ], Resolver.new(context_for(target_with_context(container))).rules.map(&:creative_id)
      end

      test "follows current parent pointers when the target's closure rows are stale" do
        old_container, current_container = Array.new(2) { create_rule_container }
        create_workflow_rule(parent: old_container)
        current_rule = create_workflow_rule(parent: current_container)
        old_parent = target_with_context(old_container)
        current_parent = target_with_context(current_container)
        target = create_workflow_creative(description: "Moved target", parent: old_parent)
        target.update_column(:parent_id, current_parent.id)

        assert_equal [ current_rule.id ], Resolver.new(context_for(target)).rules.map(&:creative_id)
      end

      test "caps traversal at the node limit and warns once" do
        container = create_rule_container
        early = Array.new(3) { |index| create_workflow_rule(parent: container, sequence: index) }
        create_workflow_rule(parent: container, sequence: 10)
        other = create_rule_container
        create_workflow_rule(parent: other)
        warnings = []

        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          with_node_limit(4) do
            resolved = Resolver.new(context_for(target_with_context(container, other))).rules

            assert_equal early.map(&:id), resolved.map(&:creative_id)
          end
        end

        assert_equal 1, warnings.count { |message| message.include?("node limit") }
      end

      # The cap must cut the end of the DFS order: a newer rule moved to the
      # first position and rules under the first group keep their priority.
      test "applies the node limit in DFS priority order" do
        container = create_rule_container
        group = create_workflow_creative(description: "Group", parent: container, sequence: 1)
        grouped = create_workflow_rule(parent: group, sequence: 0)
        create_workflow_rule(parent: container, sequence: 2)
        create_workflow_rule(parent: container, sequence: 3)
        moved_first = create_workflow_rule(parent: container, sequence: 0)

        with_node_limit(4) do
          Rails.logger.stub(:warn, ->(_) { }) do
            assert_equal [ moved_first.id, grouped.id ],
                         Resolver.new(context_for(target_with_context(container))).rules.map(&:creative_id)
          end
        end
      end

      test "terminates on cyclic parent pointers" do
        container = create_rule_container
        child = create_workflow_creative(description: "Child", parent: container)
        rule = create_workflow_rule(parent: child)
        container.update_column(:parent_id, child.id)

        assert_equal [ rule.id ], Resolver.new(context_for(target_with_context(container))).rules.map(&:creative_id)
      end

      test "orders negative and multi-digit sequences numerically" do
        container = create_rule_container
        late = create_workflow_rule(parent: container, sequence: 10)
        early = create_workflow_rule(parent: container, sequence: 9)
        zero = create_workflow_rule(parent: container, sequence: 0)
        negative = create_workflow_rule(parent: container, sequence: -1)
        more_negative = create_workflow_rule(parent: container, sequence: -2)

        assert_equal [ more_negative.id, negative.id, zero.id, early.id, late.id ],
                     Resolver.new(context_for(target_with_context(container))).rules.map(&:creative_id)
      end

      test "stops at the node limit between start points" do
        first, second = Array.new(2) { create_rule_container }
        rule = create_workflow_rule(parent: first)
        create_workflow_rule(parent: second)
        warnings = []

        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          with_node_limit(2) do
            assert_equal [ rule.id ], Resolver.new(context_for(target_with_context(first, second))).rules.map(&:creative_id)
          end
        end

        assert_equal 1, warnings.count { |message| message.include?("node limit") }
      end

      test "caps valid parsed rules and warns with the discarded count" do
        container = create_rule_container
        rules = Array.new(Resolver::MAX_RULES + 3) { create_workflow_rule(parent: container) }
        invalid = create_workflow_rule(parent: container)
        invalid.update!(data: { "kind" => "workflow_rule", "workflow_rule" => nil })
        warnings = []

        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          resolved = Resolver.new(context_for(target_with_context(container))).rules

          assert_equal rules.first(Resolver::MAX_RULES).map(&:id), resolved.map(&:creative_id)
        end

        assert warnings.any? { |message| message.include?("Discarded 3 valid rules") }
      end

      test "compacts invalid rules while keeping them reachable" do
        container = create_rule_container
        valid = create_workflow_rule(parent: container, sequence: 0)
        invalid = create_workflow_rule(parent: container, sequence: 1)
        invalid.update!(data: { "kind" => "workflow_rule", "workflow_rule" => {} })
        resolver = Resolver.new(context_for(target_with_context(container)))

        warnings = []
        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          assert_equal [ valid.id ], resolver.rules.map(&:creative_id)
        end

        assert warnings.any? { |message| message.include?(invalid.id.to_s) }
        assert resolver.reachable_rule?(invalid.id)
        assert resolver.reachable_rule?(valid.id)
        assert_not resolver.reachable_rule?(container.id)
      end

      test "snapshots the payload and instruction of resolved rules" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container, description: "Do the thing")
        resolver = Resolver.new(context_for(target_with_context(container)))

        assert_equal rule.data["workflow_rule"].merge("instruction" => "Do the thing"), resolver.snapshot_for(rule.id)
        assert_nil resolver.snapshot_for(container.id)
      end

      test "uses one level query per tree level of each start point and one rule query" do
        containers = Array.new(3) { create_rule_container }
        containers.each { |container| 2.times { create_workflow_rule(parent: container) } }
        target = target_with_context(*containers)

        sql = capture_selects { assert_equal 6, Resolver.new(context_for(target)).rules.length }

        assert_equal 3, sql.count { |statement| statement.include?(LEVEL_QUERY) }
      end

      # outer needs two levels (inner, then its rule); inner is not walked again.
      test "does not query subtrees of start points already walked" do
        outer = create_rule_container
        inner = create_workflow_creative(description: "Inner", parent: outer)
        create_workflow_rule(parent: inner)

        sql = capture_selects { Resolver.new(context_for(target_with_context(outer, inner))).rules }

        assert_equal 2, sql.count { |statement| statement.include?(LEVEL_QUERY) }
      end

      # A large document past the node budget must not be expanded: each level
      # reads at most the budget and the walk stops once the budget is settled.
      test "bounds subtree expansion by the node budget" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container, sequence: 0)
        large = create_workflow_creative(description: "Large", parent: container, sequence: 1)
        5.times do |index|
          child = create_workflow_creative(description: "Child #{index}", parent: large, sequence: index)
          create_workflow_rule(parent: child)
        end

        sql = with_node_limit(3) do
          Rails.logger.stub(:warn, ->(_) { }) do
            capture_selects do
              assert_equal [ rule.id ], Resolver.new(context_for(target_with_context(container))).rules.map(&:creative_id)
            end
          end
        end

        levels = sql.select { |statement| statement.include?(LEVEL_QUERY) }
        assert_equal 2, levels.length
        assert levels.all? { |statement| statement.end_with?("LIMIT 3") }, levels.inspect
      end

      test "memoizes start points and rules without user lookups" do
        container = create_rule_container
        create_workflow_rule(parent: container, handler: { "type" => "agent", "agent_ids" => [ 999_999 ] })
        resolver = Resolver.new(context_for(target_with_context(container)))
        resolver.start_point_ids
        resolver.rules

        User.stub(:find_by, ->(*) { flunk "Resolver must not query users" }) do
          assert_empty capture_selects {
            resolver.start_point_ids
            resolver.rules
            resolver.reachable_rule?(1)
          }
        end
      end

      test "batches origin lookups across chained linked start points" do
        containers = Array.new(4) { create_rule_container }
        links = containers.map do |container|
          create_workflow_rule(parent: container)
          3.times.reduce(container) { |origin, depth| create_workflow_creative(description: "Link #{depth}", origin:) }
        end
        counts = [ links.first(1), links ].map do |pins|
          resolver = Resolver.new(context_for(target_with_context(*pins)))
          capture_selects { resolver.start_point_ids }.length
        end

        assert_equal counts.first, counts.last
      end

      test "preserves cycle entry origins when linked pins converge on a cycle" do
        first = create_rule_container(description: "First")
        second = create_rule_container(description: "Second", origin: first)
        first_link = create_workflow_creative(description: "First link", origin: first)
        second_link = create_workflow_creative(description: "Second link", origin: second)
        Creative.where(id: first.id).update_all(origin_id: second.id)
        target = target_with_context(second, first_link, second_link, first)

        assert_equal [ second.id, first.id ], Resolver.new(context_for(target)).start_point_ids
      end

      test "breaks cyclic inherited context references" do
        container = create_rule_container
        rule = create_workflow_rule(parent: container)
        parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ container.id ] })
        target = create_workflow_creative(description: "Target", parent:, data: { "context_ids" => [ container.id ] })
        parent.update_column(:parent_id, target.id)

        assert_equal [ rule.id ], Resolver.new(context_for(target)).rules.map(&:creative_id)
      end

      test "ignores context entries with persisted non-object metadata" do
        malformed = [ [], "workflow", 42, 1.5, true, false, nil ].map do |metadata|
          creative = create_workflow_creative(description: "Malformed context")
          Creative.where(id: creative.id).update_all([ "data = ?", metadata.to_json ])
          creative
        end
        container = create_rule_container
        rule = create_workflow_rule(parent: container)

        resolver = Resolver.new(context_for(target_with_context(*malformed, container)))

        assert_equal [ rule.id ], resolver.rules.map(&:creative_id)
      end

      [ [], "legacy", 42, 1.5, true, false, nil ].each do |metadata|
        test "inherits entries and disables through malformed target and parent #{metadata.inspect}" do
          kept, disabled = Array.new(2) { create_rule_container }
          kept_rule = create_workflow_rule(parent: kept)
          create_workflow_rule(parent: disabled)
          grandparent = create_workflow_creative(description: "Grandparent", data: {
            "context_ids" => [ disabled.id, kept.id ], "disabled_context_ids" => [ disabled.id ]
          })
          parent = create_workflow_creative(description: "Parent", parent: grandparent)
          target = create_workflow_creative(description: "Target", parent: parent)
          linked = create_workflow_creative(description: "Linked target", origin: target)
          Creative.where(id: [ parent.id, target.id ]).update_all([ "data = ?", metadata.to_json ])

          [ target, linked ].each do |creative|
            assert_equal [ kept_rule.id ], Resolver.new(context_for(creative)).rules.map(&:creative_id)
          end
        end
      end

      test "returns empty results when the context creative is absent" do
        resolver = Resolver.new("creative" => { "id" => -1 })

        assert_empty resolver.start_point_ids
        assert_empty resolver.rules
        assert_not resolver.reachable_rule?(1)
      end

      private

      def context_for(creative)
        { "creative" => { "id" => creative.id } }
      end

      def target_with_context(*creatives)
        create_workflow_creative(description: "Target", data: { "context_ids" => creatives.map(&:id) })
      end

      def with_node_limit(limit)
        original = Resolver::MAX_NODES
        Resolver.send(:remove_const, :MAX_NODES)
        Resolver.const_set(:MAX_NODES, limit)
        yield
      ensure
        Resolver.send(:remove_const, :MAX_NODES)
        Resolver.const_set(:MAX_NODES, original)
      end

      def capture_selects
        statements = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          statements << sql if sql.match?(/\A(?:SELECT|WITH)\b/)
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
        statements
      end
    end
  end
end
