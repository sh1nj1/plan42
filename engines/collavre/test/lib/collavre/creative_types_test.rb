# frozen_string_literal: true

require "test_helper"

module Collavre
  class CreativeTypesTest < ActiveSupport::TestCase
    teardown { CreativeTypes.unregister(:test_ledger) }

    test "registers inbox with today's behavior" do
      inbox = CreativeTypes.find(:inbox)
      assert_nil inbox.icon
      assert_equal :both, CreativeTypes.protection("inbox")
      assert CreativeTypes.counts_toward_progress?("inbox")
      assert CreativeTypes.prompt_context?("inbox")
      assert_nil CreativeTypes.editor("inbox")
      assert_equal({ type_icon: nil, type_icon_label: nil }, CreativeTypes.tree_icon_payload("inbox"))
    end

    test "registers workflow rules as one-way, iconed, and excluded from progress and prompts" do
      assert_equal "⚡", CreativeTypes.icon("workflow_rule")
      assert_equal :one_way, CreativeTypes.protection(:workflow_rule)
      assert_not CreativeTypes.counts_toward_progress?("workflow_rule")
      assert_not CreativeTypes.prompt_context?("workflow_rule")
      assert_equal :workflow_rule, CreativeTypes.editor("workflow_rule")
      I18n.with_locale(:ko) do
        assert_equal({ type_icon: "⚡", type_icon_label: "워크플로 규칙" }, CreativeTypes.tree_icon_payload("workflow_rule"))
      end
    end

    test "unregistered and blank types get unprotected defaults without an icon" do
      [ "", nil, "workflow", "project" ].each do |key|
        assert_nil CreativeTypes.find(key)
        assert_equal :none, CreativeTypes.protection(key)
        assert CreativeTypes.counts_toward_progress?(key)
        assert CreativeTypes.prompt_context?(key)
        assert_nil CreativeTypes.icon(key)
        assert_nil CreativeTypes.editor(key)
      end
    end

    test "client contract lists only protected types" do
      I18n.with_locale(:en) do
        assert_equal({ "inbox" => "both", "workflow_rule" => "one_way" }, CreativeTypes.protection_map)
        assert_equal({ "inbox" => "Inbox", "workflow_rule" => "Workflow rule" }, CreativeTypes.protected_labels)
      end
    end

    test "engines can register and unregister types with a custom label key" do
      type = CreativeTypes.register("test_ledger", protection: "one_way", label_key: "collavre.creatives.types.general")
      assert_equal type, CreativeTypes.find(:test_ledger)
      assert_includes CreativeTypes.all, type
      assert type.frozen?
      assert_equal "one_way", CreativeTypes.protection_map["test_ledger"]
      CreativeTypes.unregister("test_ledger")
      assert_nil CreativeTypes.find(:test_ledger)
    end

    test "rejects unknown protection modes" do
      assert_raises(ArgumentError) { CreativeTypes.register(:test_ledger, protection: :sometimes) }
      assert_nil CreativeTypes.find(:test_ledger)
    end
  end
end
