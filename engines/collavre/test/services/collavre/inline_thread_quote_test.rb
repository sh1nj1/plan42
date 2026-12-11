# frozen_string_literal: true

require "test_helper"

module Collavre
  # Quotes and inline threads as one thing: a message quoting a document opens
  # a thread on itself where the answer and the follow-ups go, and a passage
  # selected in a chat message travels with the thread message it started.
  class InlineThreadQuoteTest < ActiveSupport::TestCase
    MESSAGE_ANCHOR = Comment::InlineThread::MESSAGE_ANCHOR

    setup do
      @user = users(:one)
      @agent = users(:ai_bot)
      @document = Creative.create!(description: "<p>Document</p>", user: @user)
      @section = Creative.create!(description: "<p>Before the target phrase and after it</p>", user: @user,
                                  parent: @document)
      @topic = Topic.create!(creative: @document, user: @user, name: "Doc chat")
      @quote = comment(content: "> target phrase\n\nshorten this", quoted_creative: @section, quoted_text: "target phrase")
    end

    test "the answer to a document quote opens a thread on the quote, which later answers join" do
      assert @quote.inline_thread_host?
      assert_equal({ quoted_comment_id: @quote.id, inline_anchor: MESSAGE_ANCHOR, review_type: :question },
                   @quote.inline_reply_attributes)

      answer = reply_to(@quote)
      notice = reply_to(@quote, user: nil, skip_default_user: true)

      assert answer.message_thread?
      assert_not @quote.message_thread?
      assert_equal [ answer.id, answer.id ], [ answer, notice ].map { |c| c.reload.inline_root_id }
      assert_equal [ @quote ], Comment.where(topic: @topic).main_stream.to_a
      assert_equal answer.inline_reply_attributes.except(:inline_root_id), @quote.inline_reply_attributes
    end

    test "a quote that cannot carry threads, and an ordinary message, are answered in the main chat" do
      private_quote = comment(content: "> x", quoted_creative: @section, private: true)
      plain = comment(content: "hi")

      assert_not private_quote.inline_thread_host?
      assert_equal({}, private_quote.inline_reply_attributes)
      assert_equal({}, plain.inline_reply_attributes)
    end

    test "what is posted in the thread of a quote speaks for that quote" do
      follow_up = follow_up(review_type: nil)
      block_thread = comment(content: "why?", quoted_comment: plain_message, inline_anchor: "p1:0a1b2c3d", review_type: :question)

      assert_equal @quote, @quote.creative_quote_source
      assert_equal @quote, follow_up.creative_quote_source
      assert_equal @section, follow_up.creative_quote_target
      assert follow_up.creative_review_message?
      assert follow_up(review_type: :question).creative_question_message?
      assert_nil block_thread.creative_quote_source
      assert_not block_thread.creative_quote?
      assert_nil plain_message.creative_quote_target

      assert_equal [ @quote, follow_up ].map(&:id).sort,
                   Comment.creative_quote_turns.where(id: [ @quote, follow_up, block_thread, plain_message ]).pluck(:id).sort
    end

    test "a review asked in the thread of a quote is a document review turn" do
      review = follow_up(review_type: nil)
      task = task_for(review, status: "running")

      turn = Creatives::CreativeQuoteTurn.from_task(task)
      assert turn.review?
      assert_not turn.write_blocked?
      assert_equal @section, turn.quoted_creative
      assert Creatives::CreativeQuoteTurn.from_task(task_for(follow_up(review_type: :question))).write_blocked?

      # A delegated agent's only active task is recognised as a quote turn too.
      assert_equal task, Creatives::CreativeQuoteTurn.from_delegated_agent(@agent, nil).task
    end

    test "the draft of a review asked in the thread shows under its answer, and a rejection is noted there" do
      review = follow_up(review_type: nil)
      task = task_for(review)
      answer = reply_to(review, task: task)
      set = CreativeChangeSet.create!(actor_kind: "agent", origin: "tool", status: "draft", user: @agent, task: task,
                                      anchor_creative: @document)
      set.creative_changes.create!(creative_id: @section.id, operation: "update", position: 0,
                                   before: { "description" => "a" }, after: { "description" => "b" })

      shown = Comments::CreativeQuoteReview.for_reply(answer)
      assert_equal [ set, @section, @document ], [ shown.change_set, shown.quoted_creative, shown.scope_creative ]

      notice = Comments::CreativeQuoteRejectionNotice.call(set)
      assert_equal [ @quote.id, MESSAGE_ANCHOR, review.reload.inline_root_id ],
                   [ notice.quoted_comment_id, notice.inline_anchor, notice.inline_root_id ]
      assert_nil notice.user_id
    end

    test "a follow-up tells the agent about the passage the quote selected, as its own kind of request" do
      text = I18n.with_locale(:en) { AiAgent::CreativeQuoteContext.prepend_to("and now?", follow_up(review_type: :question)) }

      assert_includes text, "Document question: the user selected a passage of creative ##{@section.id}"
      assert_includes text, "…Before the «target phrase» and after it…"
      assert_equal "x", AiAgent::CreativeQuoteContext.prepend_to("x", plain_message)
    end

    test "a follow-up is introduced as posted under the message, not on one of its blocks" do
      text = I18n.with_locale(:en) { AiAgent::InlineThreadContext.prepend_to("and now?", follow_up) }

      assert_includes text, "posted in the thread under an earlier message by #{@user.name}"
      assert_includes text, "---\n> target phrase\n\nshorten this\n---"
      assert_not_includes text, "«"
    end

    test "the passage a thread message was started from is named to the agent" do
      anchors = [ { kind: "comment", text: "  to all  ", ranges: [ { id: plain_message.id, start: 6, end: 12 } ] } ]
      asked = comment(content: "why?", quoted_comment: plain_message, inline_anchor: "p1:0a1b2c3d", quoted_text: "Hello to all",
                      quote_anchors: anchors, review_type: :question)

      I18n.with_locale(:en) do
        text = AiAgent::InlineThreadContext.new(asked).text
        assert_includes text, "The block the thread is attached to: «Hello to all»"
        assert_includes text, "Within it, the user selected: «to all»"
        assert_includes AiAgent::InlineThreadContext.new(asked).review_scope, "«to all»"
      end
      assert_equal plain_message.id, asked.quote_source_payload[:commentId]
    end

    test "a session agent's thread session starts with the first message posted in the thread" do
      @agent.define_singleton_method(:supports_session?) { true }
      answer = reply_to(@quote, content: "shortened it")
      first = follow_up(content: "even shorter")

      result = build_for(first)
      assert result[:first_message]
      trigger = I18n.with_locale(:en) { build_for(first)[:messages].find { |m| m[:kind] == :trigger } }
      assert_includes trigger[:parts].first[:text], "[#{@agent.name}]: shortened it"

      reply_to(first, content: "done")
      second = build_for(follow_up(content: "thanks"))
      assert_not second[:first_message]
      assert_not_includes second[:messages].find { |m| m[:kind] == :trigger }[:parts].first[:text], "shortened it"

      # The main chat's session is unaffected by what its threads hold.
      assert build_for(@quote)[:first_message]
      assert_equal answer.inline_root_id, first.reload.inline_root_id
    end

    private

    def comment(**attributes)
      Comment.create!({ creative: @document, topic: @topic, user: @user, skip_dispatch: true }.merge(attributes))
    end

    def plain_message
      @plain_message ||= comment(content: "Hello to all", user: @agent)
    end

    def reply_to(trigger, **attributes)
      comment(content: "ok", user: @agent, **trigger.inline_reply_attributes, **attributes)
    end

    def follow_up(**attributes)
      comment(content: "and now?", quoted_comment: @quote, inline_anchor: MESSAGE_ANCHOR, review_type: :question, **attributes)
    end

    def task_for(trigger, status: "done")
      Task.create!(agent: @agent, creative: @document, topic_id: @topic.id, name: "Turn", status: status,
                   trigger_comment_id: trigger.id)
    end

    def build_for(trigger)
      context = { "comment" => { "id" => trigger.id, "content" => trigger.content },
                  "creative" => { "id" => @document.id }, "topic" => { "id" => @topic.id } }
      AiAgent::MessageBuilder.new(agent: @agent, context: context, original_comment: trigger).build
    end
  end
end
