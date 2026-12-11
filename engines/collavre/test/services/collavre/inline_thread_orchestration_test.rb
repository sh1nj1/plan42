# frozen_string_literal: true

require "test_helper"

module Collavre
  # How an inline thread reaches an agent and what stays out of everything
  # else: routing, the context a turn is given, unread counts, read receipts
  # and message moves.
  class InlineThreadOrchestrationTest < ActiveSupport::TestCase
    ANCHOR = "ul1/li2:0a1b2c3d"

    setup do
      @user = users(:one)
      @agent = users(:ai_bot)
      @creative = Creative.create!(user: @user, description: "Plan")
      @topic = @creative.topics.create!(name: "Plan", user: @user)
      @agent.update!(searchable: true, endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
      CreativeShare.create!(creative: @creative, user: @agent, shared_by: @user, permission: :feedback)
      CreativeSharesCache.find_or_create_by!(creative_id: @creative.id, user_id: @agent.id, permission: :feedback)
      User.where.not(llm_vendor: nil).update_all(routing_expression: nil)
      @message = post_main("- a\n- b", user: @agent)
    end

    def post_main(content, user: @user, topic: @topic)
      @creative.comments.create!(content: content, user: user, topic: topic, skip_dispatch: true)
    end

    def thread_comment(**attributes)
      @creative.comments.create!({ content: "why b?", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                   quoted_text: "b", review_type: :question, skip_dispatch: true }.merge(attributes))
    end

    def context_for(comment)
      { "event_name" => "comment_created", "creative" => { "id" => @creative.id }, "topic" => { "id" => @topic.id },
        "comment" => { "id" => comment.id, "content" => comment.content }, "chat" => { "content" => comment.content } }
    end

    test "an unaddressed thread message goes to the agent whose message it hangs on" do
      matcher = Orchestration::Matcher.new(context_for(thread_comment))

      assert_equal [ @agent ], matcher.match
      assert matcher.assignment_permits?(@agent)
    end

    test "a deferred thread turn stays with the message's author under another primary agent" do
      other = User.create!(email: "primary@example.com", name: "Primary", password: "password", llm_vendor: "openai",
                           llm_model: "gpt", email_verified_at: Time.current)
      @topic.update!(primary_agent: other)

      assert Orchestration::Matcher.new(context_for(thread_comment)).assignment_permits?(@agent)
      assert_not Orchestration::Matcher.new(context_for(post_main("hello"))).assignment_permits?(@agent)
    end

    test "a thread on a human's message and an unroutable author fall through to normal routing" do
      human_message = post_main("my notes")
      on_human = thread_comment(quoted_comment: human_message)
      assert_empty Orchestration::Matcher.new(context_for(on_human)).match

      comment = thread_comment
      CreativeShare.where(creative: @creative, user: @agent).destroy_all
      CreativeSharesCache.where(creative_id: @creative.id, user_id: @agent.id).delete_all
      assert_empty Orchestration::Matcher.new(context_for(comment)).match
    end

    test "a thread turn sees its thread and the message, a main turn sees neither thread" do
      post_main("earlier main talk")
      first = thread_comment(content: "why b?")
      reply = @creative.comments.create!(content: "because", user: @agent, skip_dispatch: true, **first.inline_reply_attributes)
      thread_comment(content: "other block", inline_anchor: "ul1/li1:ffffffff")
      follow_up = thread_comment(content: "and c?")

      texts = history_texts(follow_up)
      assert_equal [ "[#{@user.name}]: why b?", reply.content ], texts
      trigger = build(follow_up)[:messages].find { |m| m[:kind] == :trigger }.dig(:parts, 0, :text)
      assert_includes trigger, "---\n- a\n- b\n---"
      assert_includes trigger, "«b»"

      main = post_main("next main question")
      assert_equal [ @message.content, "[#{@user.name}]: earlier main talk" ], history_texts(main)
    end

    def build(trigger)
      I18n.with_locale(:en) do
        AiAgent::MessageBuilder.new(agent: @agent, context: context_for(trigger), original_comment: trigger).build
      end
    end

    def history_texts(trigger)
      build(trigger)[:messages].select { |m| m[:kind] == :chat_history }.map { |m| m.dig(:parts, 0, :text) }
    end

    test "a channel agent is handed the thread context with the trigger" do
      comment = thread_comment
      text = I18n.with_locale(:en) { AiAgent::ClaudeChannelAdapter.trigger_content(context_for(comment), @agent) }

      assert_includes text, "inline thread"
      assert_includes text, "«b»"
    end

    test "a channel agent asked for a thread review is told to answer with the whole revised message" do
      review = thread_comment(review_type: nil, content: "make b c")
      text = I18n.with_locale(:en) { AiAgent::ClaudeChannelAdapter.trigger_content(context_for(review), @agent) }

      assert_includes text, "REPLACE the original message"
      assert_includes text, "Original message:\n- a\n- b"
      assert_includes text, "applies or rejects"
      assert_includes text, "«b»"
      assert_not_includes text, "your reply is shown inside the thread"

      plain = @creative.comments.create!(content: "shorter", user: @user, topic: @topic, quoted_comment: @message,
                                         skip_dispatch: true)
      plain_text = I18n.with_locale(:en) { AiAgent::ClaudeChannelAdapter.trigger_content(context_for(plain), @agent) }
      assert_not_includes plain_text, "REPLACE the original message"
    end

    test "pre-dispatch hooks judge the thread context the agent receives" do
      comment = thread_comment
      task = Task.create!(name: "Turn", status: "running", agent: @agent, creative: @creative, topic_id: @topic.id,
                          trigger_event_payload: context_for(comment))
      hooks = Workflow::PreDispatchHooks.new(task: task, agent: @agent, context: context_for(comment), creative: @creative)

      assert_includes I18n.with_locale(:en) { hooks.context.dig("comment", "content") }, "inline thread"
    end

    test "thread comments never count as unread" do
      reader = users(:two)
      CreativeShare.create!(creative: @creative, user: reader, shared_by: @user, permission: :feedback)
      CommentReadPointer.create!(user: reader, creative: @creative, topic: @topic, last_read_comment_id: @message.id)
      thread_comment
      thread_comment(content: "second")

      index = Creatives::CommentBadgeIndex.new(user: reader)
      index.index([ @creative ])
      assert_equal 0, index.unread_count_for(@creative)
      assert_equal({}, index.unread_counts_by_topic(@creative))
      assert_equal 0, Creatives::CommentBadgeIndex.for_users(origin: @creative, users: [ reader ]).fetch(reader.id).unread_count

      CommentReadPointer.where(user: reader).delete_all
      assert_equal 1, Creatives::CommentBadgeIndex.for_users(origin: @creative, users: [ reader ]).fetch(reader.id).unread_count

      post_main("new main")
      assert_equal 2, Creatives::CommentBadgeIndex.for_users(origin: @creative, users: [ reader ]).fetch(reader.id).unread_count
    end

    test "a read receipt stays on the last main message when threads follow it" do
      reader = users(:two)
      CreativeShare.create!(creative: @creative, user: reader, shared_by: @user, permission: :read)
      newest = thread_comment
      CommentReadPointer.create!(user: reader, creative: @creative, last_read_comment_id: newest.id)

      receipts = Comments::ReadReceiptIndex.new(creative: @creative, comments: [ @message ], topic_id: @topic.id).receipts

      assert_equal({ @message.id => [ reader ] }, receipts)
    end

    test "a message takes its threads along when it moves" do
      Current.user = @user
      comment = thread_comment
      other_topic = @creative.topics.create!(name: "Other", user: @user)
      CommentMoveService.new(creative: @creative, user: @user).call(comment_ids: [ @message.id ], target_topic_id: other_topic.id)
      assert_equal other_topic.id, comment.reload.topic_id
      assert_equal 2, @creative.reload.comments_count

      destination = Creative.create!(user: @user, description: "Elsewhere")
      CommentMoveService.new(creative: @creative, user: @user).call(comment_ids: [ @message.id ], target_creative_id: destination.id)
      assert_equal [ destination.id, @message.reload.topic_id ], comment.reload.values_at(:creative_id, :topic_id)
      # The threads' share of the comment counter moves with them.
      assert_equal [ 0, 2 ], [ @creative, destination ].map { |creative| creative.reload.comments_count }
      assert_equal [ 0, 2 ], [ @creative, destination ].map { |creative| creative.comments.count }
    ensure
      Current.user = nil
    end

    test "a page snapshot taken before a move leaves the moved threads out" do
      Current.user = @user
      comment = thread_comment
      Comment.where(id: [ @message.id, comment.id ]).update_all(topic_assigned_at: 1.hour.ago)
      other_topic = @creative.topics.create!(name: "Other", user: @user)
      snapshot_at = 1.minute.ago
      CommentMoveService.new(creative: @creative, user: @user).call(comment_ids: [ @message.id ], target_topic_id: other_topic.id)

      assert_equal @message.reload.topic_assigned_at, comment.reload.topic_assigned_at
      assert_empty Topics::MessageScope.for(other_topic, user: @user, topic_assigned_before: snapshot_at)
      assert_equal [ @message.id, comment.id ], Topics::MessageScope.for(other_topic, user: @user).order(:id).ids
    ensure
      Current.user = nil
    end
  end
end
