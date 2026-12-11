# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    class InlineThreadHistoryTest < ActiveSupport::TestCase
      ANCHOR = "ul1/li2:0a1b2c3d"

      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @creative = Creative.create!(user: @user, description: "Plan")
        @topic = @creative.topics.create!(name: "Plan", user: @user)
        @message = @creative.comments.create!(content: "- alpha\n- beta", user: @agent, topic: @topic, skip_dispatch: true)
        @question = thread_comment(content: "alternatives to beta?")
        @answer = @creative.comments.create!(content: "1. gamma 2. delta", user: @agent, skip_dispatch: true,
                                             **@question.inline_reply_attributes)
      end

      def thread_comment(**attributes)
        @creative.comments.create!({ content: "q", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                     quoted_text: "beta", review_type: :question, skip_dispatch: true }.merge(attributes))
      end

      def history(comment, context = {})
        I18n.with_locale(:en) { InlineThreadHistory.prepend_to(comment.content, comment, context, agent: @agent) }
      end

      test "a follow-up carries the thread's earlier turns, oldest first, before its own text" do
        follow_up = thread_comment(content: "use the second one")

        assert_equal "Earlier messages in this inline thread, oldest first:\n---\n" \
                     "[#{@user.name}]: alternatives to beta?\n\n[#{@agent.name}]: 1. gamma 2. delta\n---\n\n" \
                     "use the second one", history(follow_up)
      end

      test "the first comment of a thread, ordinary comments and missing comments pass through" do
        plain = @creative.comments.create!(content: "hi", user: @user, topic: @topic, skip_dispatch: true)

        assert_equal "alternatives to beta?", history(@question)
        assert_equal "hi", history(plain)
        assert_equal "x", InlineThreadHistory.prepend_to("x", nil, {}, agent: @agent)
      end

      test "other threads, later comments and the comments folded into the turn are left out" do
        thread_comment(content: "elsewhere", inline_anchor: "ul1/li1:0a1b2c3d")
        folded = thread_comment(content: "one more thing")
        follow_up = thread_comment(content: "use the second one")
        thread_comment(content: "later")

        text = history(follow_up, { "comment" => { "id" => follow_up.id },
                                    Orchestration::TaskCoalescer::PAYLOAD_KEY => [ folded.id, follow_up.id ] })

        assert_includes text, "1. gamma 2. delta"
        %w[elsewhere later].each { |other| assert_not_includes text, other }
        assert_not_includes text, "one more thing"
      end

      test "history is limited to the newest turns and to the agent's size budget" do
        follow_up = thread_comment(content: "use the second one")

        @agent.stub(:chat_history_limit, 1) do
          assert_not_includes history(follow_up), "alternatives to beta?"
          assert_includes history(follow_up), "1. gamma 2. delta"
        end
        @agent.stub(:chat_history_size_limit, 40) do
          suffix = MergedTriggerComments::TRUNCATION_SUFFIX
          assert_includes history(follow_up), "[#{@user.name}]: #{'alternatives to beta?'[0, 20 - suffix.length]}#{suffix}\n\n"
          assert_includes history(follow_up), "[#{@agent.name}]: 1. gamma 2. delta\n---"
        end
        @agent.stub(:chat_history_size_limit, nil) { assert_includes history(follow_up), "alternatives to beta?" }
      end

      test "a Claude Channel dispatch delivers the thread history with the follow-up" do
        follow_up = thread_comment(content: "use the second one")
        context = { "comment" => { "id" => follow_up.id, "content" => follow_up.content } }

        text = I18n.with_locale(:en) { ClaudeChannelAdapter.trigger_content(context, @agent) }

        assert_includes text, "---\n- alpha\n- beta\n---"
        assert text.end_with?("[#{@agent.name}]: 1. gamma 2. delta\n---\n\nuse the second one")
      end

      test "both locales carry the history heading" do
        %i[en ko].each { |locale| assert I18n.exists?("collavre.ai_agent.inline_thread.history", locale) }
      end
    end
  end
end
