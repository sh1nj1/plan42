# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    class InlineThreadContextTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @creative = Creative.create!(user: @user, description: "Plan")
        @topic = @creative.topics.create!(name: "Plan", user: @user)
        @message = @creative.comments.create!(content: "- alpha\n- beta", user: @agent, topic: @topic, skip_dispatch: true)
      end

      def thread_comment(**attributes)
        @creative.comments.create!({ content: "why beta?", user: @user, quoted_comment: @message,
                                     inline_anchor: "ul1/li2:0a1b2c3d", quoted_text: "beta", review_type: :question,
                                     skip_dispatch: true }.merge(attributes))
      end

      test "a thread question is prefixed with the message and the block" do
        text = I18n.with_locale(:en) { InlineThreadContext.prepend_to("why beta?", thread_comment, reviewed_by: @agent) }

        assert_includes text, "inline thread attached to one block of an earlier message by #{@agent.name}"
        assert_includes text, "---\n- alpha\n- beta\n---"
        assert_includes text, "«beta»"
        assert text.end_with?("\n\nwhy beta?")
      end

      test "the block note is left out when no block text was sent" do
        text = I18n.with_locale(:en) { InlineThreadContext.prepend_to("q", thread_comment(quoted_text: nil)) }
        assert_not_includes text, "«"
      end

      test "ordinary comments and missing comments pass through" do
        plain = @creative.comments.create!(content: "hi", user: @user, topic: @topic, skip_dispatch: true)
        assert_equal "hi", InlineThreadContext.prepend_to("hi", plain)
        assert_equal "hi", InlineThreadContext.prepend_to("hi", nil)
      end

      test "a review of the agent's own message gets its scope from the review context instead" do
        review = thread_comment(review_type: nil, content: "make beta gamma")

        assert_equal "x", InlineThreadContext.prepend_to("x", review, reviewed_by: @agent)
        assert_includes InlineThreadContext.prepend_to("x", review), "«beta»"

        prompt = I18n.with_locale(:en) { ReviewHandler.prepend_context("make beta gamma", review, @agent) }
        assert_includes prompt, "Original message:\n- alpha\n- beta"
        assert_includes prompt, "Change only what the request asks for in that block"
        assert_includes prompt, "«beta»"
        assert_equal I18n.t("collavre.ai_agent.inline_thread.review_scope"),
                     InlineThreadContext.new(thread_comment(review_type: nil, quoted_text: " ")).review_scope
      end

      test "both locales carry the prompt strings" do
        %i[en ko].each do |locale|
          %w[context review_scope block].each do |key|
            assert I18n.exists?("collavre.ai_agent.inline_thread.#{key}", locale), "#{locale} #{key}"
          end
        end
      end
    end
  end
end
