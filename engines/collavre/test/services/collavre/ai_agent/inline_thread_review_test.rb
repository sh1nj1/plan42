# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    # A review asked in an inline thread: the agent's revision is kept as a
    # proposal in the thread instead of replacing the message, and every reply
    # to a thread message lands in that thread.
    class InlineThreadReviewTest < ActiveSupport::TestCase
      ANCHOR = "ul1/li2:0a1b2c3d"

      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @creative = Creative.create!(user: @user, description: "Plan")
        @topic = @creative.topics.create!(name: "Plan", user: @user)
        @message = @creative.comments.create!(content: "- a\n- b", user: @agent, topic: @topic, skip_dispatch: true)
        @task = Task.create!(name: "Review", status: "running", agent: @agent)
      end

      def thread_comment(**attributes)
        @creative.comments.create!({ content: "make b c", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                     quoted_text: "b", skip_dispatch: true }.merge(attributes))
      end

      def placeholder_for(trigger)
        ReplyPlaceholder.call(original_comment: trigger, agent: @agent, task: @task)
      end

      def finalize(trigger, reply, content)
        ResponseFinalizer.new(task: @task, agent: @agent, original_comment: trigger, reply_comment: reply,
                              response_content: content)
      end

      test "the placeholder joins the thread" do
        reply = placeholder_for(thread_comment)

        assert_equal [ @message.id, ANCHOR, "question" ], [ reply.quoted_comment_id, reply.inline_anchor, reply.review_type ]
        assert_equal @topic.id, reply.topic_id
      end

      test "a thread review becomes an unselected proposal and keeps its reply" do
        review = thread_comment
        reply = placeholder_for(review)
        finalizer = finalize(review, reply, "- a\n- c")

        assert_equal reply, finalizer.finalize
        assert_not finalizer.review_flow

        @message.reload
        base, proposal = @message.comment_versions.order(:version_number).to_a
        assert_equal "- a\n- b", @message.content
        assert_equal base.id, @message.selected_version_id
        assert_equal [ "- a\n- b", "- a\n- c" ], [ base.content, proposal.content ]
        assert_equal [ base.id, reply.id, review.id ], [ proposal.base_version_id, proposal.proposal_comment_id, proposal.review_comment_id ]
        assert_equal :pending, proposal.proposal_state
        assert_equal "- a\n- c", reply.reload.content
        assert_equal ANCHOR, reply.inline_anchor
        assert_equal proposal.id, @task.task_actions.find_by(action_type: "review_proposed").payload["version_id"]
      end

      test "a message edited while the agent was writing leaves the proposal stale" do
        review = thread_comment
        reply = placeholder_for(review)
        asked_about = review.inline_base_version
        @message.update!(content: "- a\n- b\n- added meanwhile")

        assert_equal reply, finalize(review, reply, "- a\n- c").finalize

        proposal = @message.comment_versions.find_by(proposal_comment_id: reply.id)
        assert_equal asked_about.id, proposal.base_version_id
        assert_equal "- a\n- b", proposal.base_version.content
        assert_equal :stale, proposal.proposal_state
        assert_equal "- a\n- b\n- added meanwhile", @message.reload.content
      end

      test "a proposal whose base version is gone is stale" do
        review = thread_comment
        other = @message.comment_versions.create!(content: "- z", version_number: @message.next_version_number)
        @message.update!(other.comment_attributes)
        review.inline_base_version.destroy!
        reply = placeholder_for(review)

        assert ReviewHandler.new(review.reload, @agent).propose("- a\n- c", task: @task, reply_comment: reply)
        assert_equal :stale, @message.comment_versions.find_by(proposal_comment_id: reply.id).proposal_state
      end

      test "a second proposal is written against the version the message showed when it was asked for" do
        request = thread_comment
        first = placeholder_for(request)
        assert ReviewHandler.new(request, @agent).propose("- a\n- c", task: @task, reply_comment: first)
        applied = @message.comment_versions.find_by(proposal_comment_id: first.id)
        @message.update!(applied.comment_attributes)

        again = thread_comment
        second = placeholder_for(again)
        assert ReviewHandler.new(again, @agent).propose("- a\n- d", task: @task, reply_comment: second)

        latest = @message.comment_versions.find_by(proposal_comment_id: second.id)
        assert_equal applied.id, latest.base_version_id
        assert_equal 3, @message.comment_versions.count
      end

      test "a hand-edited message gets a fresh base version" do
        stale = @message.comment_versions.create!(content: "old", version_number: 1)
        @message.update_columns(selected_version_id: stale.id)
        review = thread_comment

        assert ReviewHandler.new(review, @agent).propose("- a\n- c", task: @task, reply_comment: placeholder_for(review))

        base = @message.reload.selected_version
        assert_equal "- a\n- b", base.content
        assert_not_equal stale.id, base.id
      end

      test "propose is declined outside an eligible thread review" do
        review = thread_comment
        reply = placeholder_for(review)
        plain_review = @creative.comments.create!(content: "shorter", user: @user, topic: @topic, quoted_comment: @message,
                                                  skip_dispatch: true)

        assert_not ReviewHandler.new(plain_review, @agent).propose("x", task: @task, reply_comment: reply)
        assert_not ReviewHandler.new(review, @agent).propose("x", task: @task, reply_comment: nil)
        assert_not ReviewHandler.new(review, users(:two)).propose("x", task: @task, reply_comment: reply)
        assert_not ReviewHandler.new(nil, @agent).propose("x", task: @task, reply_comment: reply)
        assert_empty @message.comment_versions.proposals
      end

      test "an ordinary review still replaces the message in place" do
        review = @creative.comments.create!(content: "shorter", user: @user, topic: @topic, quoted_comment: @message,
                                            skip_dispatch: true)
        finalizer = finalize(review, placeholder_for(review), "- ab")

        assert_equal @message, finalizer.finalize
        assert finalizer.review_flow
        assert_equal "- ab", @message.reload.content
      end

      test "a thread question is answered in the thread, with or without a placeholder" do
        question = thread_comment(review_type: :question)
        reply = placeholder_for(question)
        assert_equal reply, finalize(question, reply, "because").finalize
        assert_equal [ "because", ANCHOR ], [ reply.reload.content, reply.inline_anchor ]

        direct = finalize(question, nil, "also").finalize
        assert_equal [ @message.id, ANCHOR, "question" ], [ direct.quoted_comment_id, direct.inline_anchor, direct.review_type ]
        assert_equal 0, @message.comment_versions.count
      end

      test "a channel reply to a thread message joins the thread" do
        question = thread_comment(review_type: :question)
        task = Task.create!(name: "Reply", creative: @creative, topic_id: @topic.id, agent: @agent, status: "delegated",
                            trigger_event_payload: { "comment" => { "id" => question.id } })
        other = Task.create!(name: "Reply", creative: @creative, topic_id: @topic.id, agent: @agent, status: "delegated")

        assert_equal [ @message.id, ANCHOR ], channel_reply(task).values_at(:quoted_comment_id, :inline_anchor)
        assert_nil channel_reply(other).inline_anchor
        assert_nil channel_reply(nil).inline_anchor
      end

      test "a channel reply to a thread review becomes a proposal on the message" do
        review = thread_comment
        asked_about = review.inline_base_version
        task = Task.create!(name: "Review", creative: @creative, topic_id: @topic.id, agent: @agent, status: "delegated",
                            trigger_event_payload: { "comment" => { "id" => review.id } })

        reply = channel_reply(task, text: "- a\n- c")

        proposal = @message.reload.comment_versions.find_by(proposal_comment_id: reply.id)
        assert_equal [ "- a\n- c", asked_about.id, review.id ], proposal.values_at(:content, :base_version_id, :review_comment_id)
        assert_equal :pending, proposal.proposal_state
        assert_equal "- a\n- b", @message.content
        assert_equal [ @message.id, ANCHOR ], reply.values_at(:quoted_comment_id, :inline_anchor)
        assert_equal proposal.id, task.task_actions.find_by(action_type: "review_proposed").payload["version_id"]
      end

      test "a channel reply to a thread question or an ordinary review proposes nothing" do
        question = thread_comment(review_type: :question)
        plain_review = @creative.comments.create!(content: "shorter", user: @user, topic: @topic, quoted_comment: @message,
                                                  skip_dispatch: true)

        [ question, plain_review ].each do |trigger|
          task = Task.create!(name: "Reply", creative: @creative, topic_id: @topic.id, agent: @agent, status: "delegated",
                              trigger_event_payload: { "comment" => { "id" => trigger.id } })
          assert channel_reply(task).persisted?
        end

        assert_empty @message.reload.comment_versions.proposals
        assert_equal "- a\n- b", @message.content
      end

      def channel_reply(task, text: "done")
        claim_service = Object.new
        claim_service.define_singleton_method(:link_reply) { |**| nil }
        claim_service.define_singleton_method(:finalize) { |**| nil }
        Workflow::PostResponseHooks.stub(:enqueue, nil) do
          TaskReplyService.new(
            topic: @topic, current_user: @user, text: text, requested_task_id: task&.id,
            agent_resolver: ->(*) { @agent }, task_claimer: ->(*) { task }, claim_service: claim_service
          ).call.comment
        end
      end
    end
  end
end
