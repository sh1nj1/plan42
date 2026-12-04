# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    class WorkflowContextTest < ActiveSupport::TestCase
      test "labels each rule's context with its rule id" do
        text = WorkflowContext.text([ { rule_id: 3, content: "Be brief" }, { rule_id: 9, content: "Cite sources" } ])

        assert_equal <<~TEXT.chomp, text
          #{format(WorkflowContext::HEADER, ids: '3, 9')}
          <workflow_rule_context rule_id="3">
          Be brief
          </workflow_rule_context>
          <workflow_rule_context rule_id="9">
          Cite sources
          </workflow_rule_context>
        TEXT
        assert_nil WorkflowContext.text([])
        assert_nil WorkflowContext.message([])
        assert_equal({ role: "user", kind: :workflow_context, parts: [ { text: text } ] },
                     WorkflowContext.message([ { rule_id: 3, content: "Be brief" }, { rule_id: 9, content: "Cite sources" } ]))
      end

      test "appends the context to delivered text" do
        contexts = [ { rule_id: 3, content: "Be brief" } ]

        assert_equal "Hi\n\n#{WorkflowContext.text(contexts)}", WorkflowContext.append_to("Hi", contexts)
        assert_equal WorkflowContext.text(contexts), WorkflowContext.append_to(nil, contexts)
        assert_equal "Hi", WorkflowContext.append_to("Hi", [])
      end

      test "caps the total context, cutting the rule that crosses it and dropping the rest" do
        first = { rule_id: 1, content: "a" * 5000, author_id: 4 }
        second = { rule_id: 2, content: "b" * 5000, author_id: 4 }
        third = { rule_id: 3, content: "c" * 10 }
        logged = []

        capped = Rails.logger.stub(:warn, ->(message) { logged << message }) do
          WorkflowContext.cap([ first, second, third ])
        end

        assert_equal [ 1, 2 ], capped.map { |entry| entry[:rule_id] }
        assert_equal WorkflowContext::MAX_TOTAL_CHARS, capped.sum { |entry| entry[:content].length }
        assert_equal 4, capped.last[:author_id]
        assert_equal [ "[WorkflowContext] truncated 2010 chars over 8000" ], logged
      end

      test "leaves context within the cap untouched" do
        contexts = [ { rule_id: 1, content: "short" } ]

        Rails.logger.stub(:warn, ->(_) { flunk "nothing was cut" }) do
          assert_equal contexts, WorkflowContext.cap(contexts)
        end
      end
    end
  end
end
