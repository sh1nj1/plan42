require "test_helper"

module Collavre
  module SystemEvents
    class VocabularyTest < ActiveSupport::TestCase
      test "comment_created is registered with its payload shape and sources" do
        definition = Vocabulary.fetch(:comment_created)

        assert Vocabulary.known?("comment_created")
        assert_includes Vocabulary.names, "comment_created"
        assert_equal %w[comment creative], definition.required_keys
        assert_includes definition.sources, "comment_callback"
        assert_includes definition.sources, "a2a"
      end

      test "child_added is a rule-only event about a new child and its parent" do
        definition = Vocabulary.fetch(:child_added)

        assert_equal %w[creative parent], definition.required_keys
        assert_equal %w[child_added], definition.sources
        assert Vocabulary.rule_only?("child_added")
        assert_not Vocabulary.rule_only?("comment_created")
        assert_not Vocabulary.rule_only?("deploy_requested")
      end

      test "creative_completed is a rule-only event about a completed creative" do
        definition = Vocabulary.fetch(:creative_completed)

        assert_equal %w[creative], definition.required_keys
        assert_equal %w[creative_completed], definition.sources
        assert Vocabulary.rule_only?("creative_completed")
        assert_not Vocabulary.hook?("creative_completed")
      end

      test "post_response is a hook event about an agent reply" do
        definition = Vocabulary.fetch(:post_response)

        assert_equal %w[comment creative], definition.required_keys
        assert_equal %w[agent_reply], definition.sources
        assert Vocabulary.hook?("post_response")
        assert Vocabulary.rule_only?("post_response")
        assert_not Vocabulary.hook?("comment_created")
        assert_not Vocabulary.hook?("deploy_requested")
      end

      test "pre_dispatch is a hook event about an agent turn" do
        definition = Vocabulary.fetch(:pre_dispatch)

        assert_equal %w[comment creative], definition.required_keys
        assert_equal %w[agent_turn], definition.sources
        assert Vocabulary.hook?("pre_dispatch")
        assert Vocabulary.rule_only?("pre_dispatch")
        assert_raises(ArgumentError) { Dispatcher.dispatch("pre_dispatch", {}) }
      end

      test "the dispatcher refuses a hook event" do
        error = assert_raises(ArgumentError) { Dispatcher.dispatch("post_response", {}) }

        assert_match(/hook event/, error.message)
      end

      test "an unregistered event raises and is not known" do
        error = assert_raises(Vocabulary::UnknownEvent) { Vocabulary.fetch("deploy_requested") }

        assert_match(/deploy_requested/, error.message)
        assert_match(/comment_created/, error.message)
        assert_not Vocabulary.known?("deploy_requested")
        assert_not Vocabulary.known?(nil)
      end

      test "missing keys accepts symbol or string payload keys and treats nil as absent" do
        assert_equal %w[creative], Vocabulary.missing_keys("comment_created", { "comment" => {} })
        assert_empty Vocabulary.missing_keys("comment_created", { comment: {}, creative: {} })
        assert_equal %w[creative], Vocabulary.missing_keys(
          "comment_created", { "comment" => {}, "creative" => nil }
        )
      end

      test "an unknown event has no declared missing payload keys" do
        assert_empty Vocabulary.missing_keys("deploy_requested", {})
        assert Vocabulary::EVENTS.frozen?
      end
    end
  end
end
