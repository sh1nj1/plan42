# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    class ChatHistoryWindowTest < ActiveSupport::TestCase
      Row = Struct.new(:id, :content, :user_id)

      def window(rows, budget)
        agent = users(:ai_bot)
        ChatHistoryWindow.new(rows.map { |r| Row.new(r.id, r.content, agent.id) }, agent: agent, budget: budget)
      end

      test "a budget too small for the full marker still marks the cut with an ellipsis" do
        picks = window([ Row.new(2, "abcdefghij") ], 3).picks

        assert_equal [ "ab…" ], picks.map(&:content)
        assert picks.first.truncated
      end

      test "a budget that cannot hold the marker and some text omits the comment instead" do
        subject = window([ Row.new(2, "abcdefghij"), Row.new(1, "old") ], 1)

        assert_empty subject.picks
        assert_equal [ 2, 1 ], subject.omitted_ids
      end

      test "an empty budget picks nothing and omits every candidate" do
        rows = [ Row.new(2, "new"), Row.new(1, "old") ]
        subject = window(rows, 0)

        assert_empty subject.picks
        assert_equal [ 2, 1 ], subject.omitted_ids
      end

      test "selection stops at the first misfit instead of skipping to a smaller older row" do
        rows = [ Row.new(3, "ccc"), Row.new(2, "b" * 50), Row.new(1, "a") ]
        subject = window(rows, 10)

        assert_equal [ 3 ], subject.picks.map { |p| p.comment.id }
        assert_equal [ 2, 1 ], subject.omitted_ids
      end
    end

    class ChatHistoryWindowRenderTest < ActiveSupport::TestCase
      Row = Struct.new(:id, :content, :user_id, :user)

      test "labels people by name, falls back to unknown, and leaves the agent's own turns bare" do
        agent = users(:ai_bot)
        person = users(:one)
        rows = [
          Row.new(3, "mine", agent.id, agent),
          Row.new(2, "orphaned", person.id + 10_000, nil),
          Row.new(1, "hi", person.id, person)
        ]

        picks = ChatHistoryWindow.new(rows, agent: agent, budget: 1_000).picks

        assert_equal [ "[#{person.name}]: hi", "[unknown]: orphaned", "mine" ], picks.map(&:content)
        assert_equal %w[user user model], picks.map(&:role)
      end
    end

    class HistoryNoticeTest < ActiveSupport::TestCase
      test "has no message until something is omitted, and pluralizes the count" do
        notice = HistoryNotice.new(topic_id: 9)
        assert_nil notice.message

        I18n.with_locale(:en) { notice.omit([ 4 ]) }
        assert_includes I18n.with_locale(:en) { notice.message }.dig(:parts, 0, :text), "1 earlier comment omitted"

        I18n.with_locale(:ko) { notice.omit([ 6 ]) }
        text = notice.message.dig(:parts, 0, :text)
        assert_includes text, "2개 생략"
        assert_includes text, "max_message_id=6"
      end
    end
  end
end
