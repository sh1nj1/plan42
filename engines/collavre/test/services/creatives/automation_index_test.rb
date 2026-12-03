# frozen_string_literal: true

require "test_helper"

module Collavre
  module Creatives
    class AutomationIndexTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @library = create_creative("Automation library")
        @rule = create_rule("Rule", parent: @library)
        create_rule("Nested rule", parent: create_rule("Outer rule", parent: @library))
        create_rule("Archived branch rule", parent: create_creative("Folder", parent: @library, archived_at: Time.current))
        create_rule("Archived rule", parent: @library, archived_at: Time.current)
        create_rule("Deep rule", parent: create_creative("Doc", parent: @library))
        @target = create_creative("Tasks")
      end

      test "rows without contexts or loops have no payload" do
        assert_nil AutomationIndex.new([ @target ]).payload_for(@target)
      end

      test "counts the rules the resolver reaches from the row's own contexts" do
        link_contexts(@target, @library)
        child = create_creative("Inherited", parent: @target)

        index = AutomationIndex.new([ @target, child ])

        assert_equal({ rule_count: 3, loop: nil }, index.payload_for(@target))
        assert_nil index.payload_for(child), "inherited contexts show no badge"
      end

      test "a linked rule counts itself and linked shells resolve to their origin" do
        shell = create_creative("Shell", origin: @library)
        create_rule("Below a linked rule", parent: @rule)
        link_contexts(@target, @rule, shell)

        assert_equal 3, AutomationIndex.new([ @target ]).payload_for(@target)[:rule_count]

        link_contexts(@target, @rule)
        assert_equal 1, AutomationIndex.new([ @target.reload ]).payload_for(@target)[:rule_count],
                     "nothing below a linked rule counts"
      end

      test "context_rule_counts counts the rules each context reaches" do
        doc = create_creative("Plain doc")
        archived = create_creative("Archived library", archived_at: Time.current)
        create_rule("Hidden", parent: archived)
        shell = create_creative("Shell", origin: @library)

        counts = AutomationIndex.context_rule_counts([ @library.id, @rule.id, shell.id, doc.id, archived.id ])

        assert_equal({ @library.id => 3, @rule.id => 1, shell.id => 3 }, counts,
                     "contexts without rules and archived ones are left out")
        assert_equal({}, AutomationIndex.context_rule_counts([]))
      end

      test "disabled contexts, archived contexts and the row itself are left out" do
        archived = create_creative("Archived library", archived_at: Time.current)
        create_rule("Hidden", parent: archived)
        link_contexts(@target, archived, @target)
        assert_nil AutomationIndex.new([ @target ]).payload_for(@target)

        link_contexts(@target, @library, disabled: [ @library ])
        assert_nil AutomationIndex.new([ @target.reload ]).payload_for(@target)

        parent = create_creative("Parent")
        parent.update!(data: { "disabled_context_ids" => [ @library.id ] })
        child = create_creative("Child", parent: parent)
        link_contexts(child, @library)
        assert_nil AutomationIndex.new([ child ]).payload_for(child)
      end

      test "linked rows take the origin's contexts" do
        link_contexts(@target, @rule)
        shell = create_creative("Tasks shell", origin: @target)

        assert_equal 1, AutomationIndex.new([ shell ]).payload_for(shell)[:rule_count]
      end

      test "shows the row's most relevant live loop" do
        qa = @target.topics.create!(name: "QA", user: @user)
        seed_loop!(@target, TriggerLoopConfig.build(qa.id, state: "paused", current_iteration: 2, max_iterations: 5))
        seed_loop!(@target, TriggerLoopConfig.build(@target.main_topic.id, source: "keep", state: "running",
                                                    current_iteration: 3, agent_id: users(:ai_bot).id))
        LoopRun.find_by(topic_id: qa.id).touch

        payload = AutomationIndex.new([ @target ]).payload_for(@target)

        assert_equal({ rule_count: 0,
                       loop: { state: "running", iteration: 3, max: 10, source: "keep", agent_name: "AI Bot" } }, payload)
      end

      test "a linked row shows its origin's loop" do
        seed_loop!(@target, TriggerLoopConfig.build(@target.main_topic.id, state: "completed", current_iteration: 4))
        shell = create_creative("Tasks shell", origin: @target)

        loop = AutomationIndex.new([ shell ]).payload_for(shell)[:loop]

        assert_equal [ "completed", 4, nil ], loop.values_at(:state, :iteration, :agent_name)
      end

      test "resolves a batch of rows in a fixed number of queries" do
        rows = Array.new(4) { |i| create_creative("Row #{i}") }
        rows.each { |row| link_contexts(row, @library) }
        rows.each { |row| seed_loop!(row, TriggerLoopConfig.build(row.main_topic.id)) }

        single = [ Creative.find(rows.first.id) ]
        batch = rows.map { |row| Creative.find(row.id) }

        assert_equal count_queries { payload_all(single) }, count_queries { payload_all(batch) }
      end

      private

      def create_creative(description, **attributes)
        Creative.create!(user: @user, description: description, **attributes)
      end

      def create_rule(description, **attributes)
        create_creative(description, data: { "kind" => "workflow_rule" }, **attributes)
      end

      def link_contexts(creative, *contexts, disabled: [])
        data = { "context_ids" => contexts.map(&:id), "disabled_context_ids" => disabled.map(&:id) }
        creative.update!(data: (creative.data || {}).merge(data))
      end

      def payload_all(rows)
        index = AutomationIndex.new(rows)
        rows.each { |row| index.payload_for(row) }
      end

      def count_queries(&block)
        count = 0
        counter = ->(*, payload) { count += 1 unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
        count
      end
    end
  end
end
