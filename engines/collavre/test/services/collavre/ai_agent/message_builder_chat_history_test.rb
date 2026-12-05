# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    # Chat history used to be fitted oldest first, so an over-budget window
    # silently lost its *newest* comments — and one large old comment emptied
    # it altogether, which also flagged the turn first_message. These cover
    # the newest-first window, the omission notice and the counts reported.
    class MessageBuilderChatHistoryTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @creative = creatives(:tshirt)
        @agent = users(:ai_bot)
        @topic = @creative.topics.create!(name: "History budget", user: @user)
      end

      def post(content, topic: @topic, at: nil)
        comment = @creative.comments.create!(content: content, user: @user, topic: topic, skip_dispatch: true)
        comment.update_columns(created_at: at) if at
        comment
      end

      def line(comment)
        "[#{@user.name}]: #{comment.content}"
      end

      def configure(context)
        @agent.update!(agent_conf: { "context" => context }.to_json)
      end

      def build(trigger, topic: @topic)
        context = {
          "creative" => { "id" => @creative.id },
          "comment" => { "id" => trigger.id, "content" => trigger.content }
        }
        context["topic"] = { "id" => topic.id } if topic
        I18n.with_locale(:en) do
          MessageBuilder.new(agent: @agent, context: context, original_comment: trigger).build
        end
      end

      def history(result)
        result[:messages].select { |m| m[:kind] == :chat_history }
      end

      def history_texts(result)
        history(result).map { |m| m.dig(:parts, 0, :text) }
      end

      def notice(result)
        result[:messages].find { |m| m[:kind] == HistoryNotice::KIND }
      end

      def total(result)
        result[:messages].sum { |m| m[:parts].sum { |p| p[:text].to_s.length } }
      end

      # Four equal-length comments, oldest first.
      def conversation
        %w[A B C D].map { |tag| post("#{tag}#{tag.downcase * 39}") }
      end

      test "an over-budget window keeps the newest comments, in order, and says how many were left out" do
        a, b, c, d = conversation
        configure("chat_history_size" => line(c).length + line(d).length)

        result = build(post("now"))

        assert_equal [ line(c), line(d) ], history_texts(result)
        assert_equal [ c.id, d.id ], history(result).map { |m| m[:comment_id] }
        assert_equal 2, result[:history_omitted]
        assert_equal false, result[:history_truncated]
        assert_not result[:first_message]

        text = notice(result).dig(:parts, 0, :text)
        assert_includes text, "2 earlier comments omitted"
        assert_includes text, "topic_ids=#{@topic.id}"
        assert_includes text, "max_message_id=#{b.id}"
        assert_operator result[:messages].index(notice(result)), :<, result[:messages].index(history(result).first),
          "the notice reads before the history it describes"
        assert_not_includes history_texts(result).join, a.content
      end

      test "history that exactly fills the budget loses nothing and carries no notice" do
        comments = conversation
        configure("chat_history_size" => comments.sum { |c| line(c).length })

        result = build(post("now"))

        assert_equal comments.map { |c| line(c) }, history_texts(result)
        assert_nil notice(result)
        assert_equal 0, result[:history_omitted]
      end

      test "a newest comment over the budget alone is shortened, not dropped, and not claimed as delivered" do
        older = post("short and older")
        post("H" * 300)
        configure("chat_history_size" => 100)

        result = build(post("now"))

        assert_equal 1, history(result).size
        entry = history(result).first
        assert_equal 100, entry.dig(:parts, 0, :text).length
        assert entry.dig(:parts, 0, :text).end_with?(MergedTriggerComments::TRUNCATION_SUFFIX)
        assert_nil entry[:comment_id], "a partly delivered comment must not stand in for its own dispatch"
        assert_equal true, result[:history_truncated]
        assert_equal 1, result[:history_omitted]
        assert_includes notice(result).dig(:parts, 0, :text), "max_message_id=#{older.id}"
      end

      # The original bug: a large old comment ended the oldest-first loop at
      # once, so nothing at all was delivered and the turn read as a first message.
      test "a large old comment no longer empties the history or makes the turn look new" do
        big = post("B" * 500)
        recent = [ post("recent one"), post("recent two") ]
        configure("chat_history_size" => 100)

        result = build(post("now"))

        assert_equal recent.map { |c| line(c) }, history_texts(result)
        assert_equal 1, result[:history_omitted]
        assert_includes notice(result).dig(:parts, 0, :text), "max_message_id=#{big.id}"
        assert_not result[:first_message]
      end

      test "a turn whose history is all omitted is still not a first message" do
        conversation
        configure("chat_history_size" => 0)

        result = build(post("now"))

        assert_empty history(result)
        assert_equal 4, result[:history_omitted]
        assert_equal false, result[:history_truncated]
        assert_not result[:first_message]
      end

      test "history switched off by chat_history 0 is not a first message either" do
        conversation
        configure("chat_history" => 0)

        result = build(post("now"))

        assert_empty history(result)
        assert_nil notice(result), "comments outside the window are not omissions"
        assert_equal 0, result[:history_omitted]
        assert_not result[:first_message]
      end

      test "a topic with no prior comments is a first message with nothing omitted" do
        result = build(post("hello"))

        assert result[:first_message]
        assert_not result[:context_changed]
        assert_equal 0, result[:history_omitted]
        assert_nil notice(result)
      end

      # max_message_id must cover every omitted comment. History is ordered by
      # created_at, so "oldest delivered id - 1" would miss a comment moved in
      # from another topic: older by time, newer by id.
      test "every omitted comment falls inside the advertised max_message_id" do
        kept = [ post("kept one #{'k' * 30}"), post("kept two #{'k' * 30}") ]
        moved_in = post("moved in #{'m' * 30}", at: 1.day.ago)
        configure("chat_history_size" => kept.sum { |c| line(c).length })

        result = build(post("now"))

        assert_equal kept.map { |c| line(c) }, history_texts(result)
        assert_operator moved_in.id, :>, kept.first.id
        assert_includes notice(result).dig(:parts, 0, :text), "max_message_id=#{moved_in.id}"
      end

      test "history in a creative's main topic gets a count-only notice" do
        # Comments are given a topic on create; a row without one is legacy data.
        a, b = %w[A B].map { |tag| post("#{tag * 40}") }
        trigger = post("now")
        Comment.where(id: [ a.id, b.id, trigger.id ]).update_all(topic_id: nil)
        trigger.reload
        configure("chat_history_size" => line(a).length)

        result = build(trigger, topic: nil)

        text = notice(result).dig(:parts, 0, :text)
        assert_includes text, "1 earlier comment omitted"
        assert_not_includes text, "topic_messages", "a main topic cannot be read back by id"
      end

      test "entries the prompt budget sheds are added to the same count" do
        window = 2 * line(conversation.last).length
        configure("chat_history_size" => window)
        trigger = post("now")
        unbounded = build(trigger)
        assert_equal 2, unbounded[:history_omitted]

        configure("chat_history_size" => window, "max_prompt_chars" => total(unbounded) - 1)
        result = build(trigger)

        assert_equal 1, history(result).size
        assert_equal 3, result[:history_omitted]
        assert_includes notice(result).dig(:parts, 0, :text), "3 earlier comments omitted"
        assert_operator total(result), :<=, total(unbounded) - 1
      end

      test "a session agent spends no prompt budget on history or a notice it is never sent" do
        conversation
        trigger = post("now")
        conf = ->(cap) { { "context" => { "chat_history_size" => 1, "max_prompt_chars" => cap }, "session" => { "enabled" => true } } }
        @agent.update!(agent_conf: conf.call(1_000_000).to_json)
        unbounded = build(trigger)

        @agent.update!(agent_conf: conf.call(total(unbounded)).to_json)
        result = build(trigger)

        assert_nil notice(result)
        assert_empty history(result)
        assert_equal unbounded[:messages], result[:messages], "nothing sent may be shrunk to make room"
        assert_equal false, result[:first_message], "the conversation still has a past"
        assert_equal 0, result[:history_omitted]
        assert_equal false, result[:history_truncated]
      end

      test "a notice that cannot fit is dropped whole and the count is still reported" do
        conversation
        configure("chat_history_size" => 1, "max_prompt_chars" => 40)

        result = build(post("now"))

        assert_nil notice(result)
        assert_empty history(result)
        assert result[:messages].none? { |m| m.dig(:parts, 0, :text).to_s.include?("earlier comm") },
          "no half-cut notice may survive"
        assert_equal 4, result[:history_omitted]
        assert_equal false, result[:history_truncated],
          "the shortened entry was shed, so nothing was partly delivered"
        assert_operator total(result), :<=, 40
      end
    end
  end
end
