# frozen_string_literal: true

require "test_helper"

module Collavre
  class CreativeWorkflowTest < ActiveSupport::TestCase
    test "the workflow creative type is gone" do
      assert_not Creative.method_defined?(:workflow?)
      assert_nil CreativeTypes.find("workflow")
    end

    test "workflow_rule? identifies workflow rule metadata" do
      assert_predicate Creative.new(data: { "kind" => "workflow_rule" }), :workflow_rule?
      refute_predicate Creative.new(data: { "kind" => "workflow" }), :workflow_rule?
    end

    test "workflow_rule? is false without matching metadata" do
      refute_predicate Creative.new, :workflow_rule?
    end

    [ [], [ { "kind" => "workflow_rule" } ], "workflow_rule", 42, 1.5, true, false, nil ].each do |metadata|
      test "workflow_rule? is false for non-object metadata #{metadata.inspect}" do
        refute_predicate Creative.new(data: metadata), :workflow_rule?
      end
    end
  end
end
