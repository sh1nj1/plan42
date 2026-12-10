# frozen_string_literal: true

require "test_helper"

module Collavre
  class Comment
    class InlineThreadTest < ActiveSupport::TestCase
      include ActionCable::TestHelper

      ANCHOR = "ul1/li2:0a1b2c3d"

      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @creative = Creative.create!(user: @user, description: "Plan")
        @topic = @creative.topics.create!(name: "Plan", user: @user)
        @message = @creative.comments.create!(content: "- a\n- b", user: @agent, topic: @topic, skip_dispatch: true)
      end

      # [action, target] of each Turbo stream broadcast made by the block.
      def stream_broadcasts
        capture_broadcasts([ @creative.to_gid_param, "comments" ].join(":")) { yield }.map do |html|
          html.match(/<turbo-stream action="(\w+)" target="([^"]+)"/).captures
        end
      end

      def thread_comment(**attributes)
        @creative.comments.create!({ content: "why b?", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                     review_type: :question, skip_dispatch: true }.merge(attributes))
      end

      test "a thread comment stays out of the main stream and adopts its message's topic" do
        other_topic = @creative.topics.create!(name: "Other", user: @user)
        comment = thread_comment(topic: other_topic)

        assert comment.inline_thread?
        assert_equal @topic.id, comment.topic_id
        assert_includes Comment.inline_threads, comment
        assert_not_includes Comment.main_stream, comment
        assert_includes Comment.main_stream, @message
        assert_not @message.inline_thread?
      end

      test "anchor must be well formed and short" do
        [ "ul1/li2", "UL1/li2:0a1b2c3d", "ul1/li2:xyz", "#{'a1/' * 50}a1:0a1b2c3d" ].each do |anchor|
          comment = @creative.comments.build(content: "x", user: @user, quoted_comment: @message, inline_anchor: anchor)
          assert_not comment.valid?, anchor
          assert comment.errors.added?(:inline_anchor, :invalid)
        end
      end

      test "a thread needs a threadable message of the same creative and cannot be private" do
        orphan = @creative.comments.build(content: "x", user: @user, inline_anchor: ANCHOR)
        assert_not orphan.valid?
        assert orphan.errors.added?(:quoted_comment, :blank)

        elsewhere = Creative.create!(user: @user, description: "Other")
        foreign = elsewhere.comments.build(content: "x", user: @user, quoted_comment: @message, inline_anchor: ANCHOR)
        assert_not foreign.valid?
        assert foreign.errors.added?(:quoted_comment, :invalid)

        nested = @creative.comments.build(content: "x", user: @user, quoted_comment: thread_comment, inline_anchor: ANCHOR)
        assert_not nested.valid?

        secret = @creative.comments.build(content: "x", user: @user, quoted_comment: @message, inline_anchor: ANCHOR, private: true)
        assert_not secret.valid?
        assert secret.errors.added?(:private, :invalid)
      end

      test "inline_threadable? excludes system, private and thread comments" do
        assert @message.inline_threadable?
        assert_not thread_comment.inline_threadable?
        assert_not @creative.comments.create!(content: "note", user: nil, skip_default_user: true).inline_threadable?
        assert_not @creative.comments.create!(content: "secret", user: @user, private: true).inline_threadable?
      end

      test "replies inherit the thread and are never review requests" do
        comment = thread_comment(review_type: nil)

        assert comment.review_message?
        assert_equal({ quoted_comment_id: @message.id, inline_anchor: ANCHOR, inline_root_id: comment.id,
                       review_type: :question }, comment.inline_reply_attributes)
        assert_equal({}, @message.inline_reply_attributes)

        reply = @creative.comments.create!(content: "because", user: @agent, skip_dispatch: true, **comment.inline_reply_attributes)
        assert_not reply.review_message?
        assert_equal [ comment, reply ], comment.inline_thread_siblings.order(:id).to_a
        assert_equal [ comment, reply ], @message.inline_thread_comments.to_a
      end

      test "a thread is its root, whatever anchor its later comments carry" do
        first = thread_comment
        other = thread_comment(inline_anchor: "p1:ffffffff")
        # The block was edited: the follow-up carries the block's new anchor.
        moved = thread_comment(inline_anchor: "ul1/li3:99999999", inline_root_id: first.id)
        unnamed = thread_comment

        assert_equal [ first.id, other.id, first.id, first.id ], [ first, other, moved, unnamed ].map(&:inline_root_id)
        assert_equal [ first, moved, unnamed ], moved.inline_thread_siblings.order(:id).to_a
        assert_equal [ other ], other.inline_thread_siblings.to_a
        assert_equal first.id, moved.inline_reply_attributes[:inline_root_id]
      end

      test "a comment cannot join a thread of another message or one that does not exist" do
        elsewhere = @creative.comments.create!(content: "- x", user: @agent, topic: @topic, skip_dispatch: true)
        foreign = thread_comment(quoted_comment: elsewhere)

        [ foreign.id, @message.id, 0 ].each do |root|
          comment = @creative.comments.build(content: "?", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                             inline_root_id: root, skip_dispatch: true)
          assert_not comment.valid?, "root #{root}"
          assert comment.errors.of_kind?(:inline_root_id, :invalid)
        end
      end

      test "a review request records the version of the agent message it was asked about" do
        question = thread_comment(review_type: :question)
        assert_nil question.inline_base_version_id
        assert_equal 0, @message.comment_versions.count

        human = @creative.comments.create!(content: "mine", user: @user, topic: @topic, skip_dispatch: true)
        assert_nil thread_comment(quoted_comment: human, review_type: nil).inline_base_version_id

        first = thread_comment(review_type: nil)
        base = first.inline_base_version
        assert_equal [ @message.content, base.id ], [ base.content, @message.reload.selected_version_id ]
        assert_equal base, thread_comment(review_type: nil).inline_base_version

        # Edited by hand since: the selected version no longer says what the message does.
        @message.update_columns(content: "- a\n- z")
        fresh = thread_comment(review_type: nil).inline_base_version
        assert_not_equal base, fresh
        assert_equal [ "- a\n- z", fresh.id ], [ fresh.content, @message.reload.selected_version_id ]
      end

      test "a first comment posted while another opens the same block joins that thread" do
        late = @creative.comments.build(content: "me too", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                        review_type: :question, skip_dispatch: true)
        first = nil
        # The other request commits after this one validated, before it gets the topic lock.
        late.define_singleton_method(:lock_destination_topic) { first ||= thread_comment_for_race and super() }
        test = self
        late.define_singleton_method(:thread_comment_for_race) { test.send(:thread_comment) }
        late.save!

        assert_equal [ first.id, first.id ], [ first.reload.inline_root_id, late.reload.inline_root_id ]
        assert_equal [ first, late ], late.inline_thread_siblings.order(:id).to_a
      end

      test "a comment posted while its message moves away is rejected" do
        elsewhere = @creative.topics.create!(name: "Elsewhere", user: @user)
        late = @creative.comments.build(content: "why b?", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                        review_type: :question, skip_dispatch: true)
        message = @message
        # The move commits after this comment validated, before it gets the topic lock.
        late.define_singleton_method(:lock_destination_topic) do
          Comment.find(message.id).update!(topic: elsewhere)
          super()
        end

        assert_no_difference -> { Comment.count } do
          assert_not late.save
        end
        assert late.errors.of_kind?(:quoted_comment, :invalid)
      end

      test "a thread on a legacy message without a topic is posted to the main topic" do
        @message.update_columns(topic_id: nil)

        assert_equal @creative.main_topic.id, thread_comment.topic_id
      end

      test "branching the main topic leaves inline threads behind" do
        main = @creative.main_topic(fallback_user: @user)
        message = @creative.comments.create!(content: "- a\n- b", user: @agent, topic: main, skip_dispatch: true)
        thread_comment(quoted_comment: message)

        branch = TopicBranchService.branch_main(@creative, name: "Branch")

        assert_equal [ "- a\n- b" ], branch.comments.pluck(:content)
        assert_empty branch.comments.inline_threads
      end

      test "a review request locks its topic before the message it captures" do
        order = []
        request = @creative.comments.build(content: "tighten b", user: @user, quoted_comment: @message,
                                           inline_anchor: ANCHOR, skip_dispatch: true)
        request.define_singleton_method(:lock_destination_topic) { order << :topic and super() }
        @message.define_singleton_method(:with_lock) { |*args, &block| order << :message and super(*args, &block) }
        request.save!

        assert_equal :topic, order.first
        assert_equal [ :message ], order.uniq - [ :topic ]
        assert request.inline_base_version
      end

      test "deleting the reply that carries an undecided proposal deletes the proposal" do
        request = thread_comment(review_type: nil)
        pending, rejected = Array.new(2) do |index|
          reply = @creative.comments.create!(content: "p", user: @agent, skip_dispatch: true, **request.inline_reply_attributes)
          @message.comment_versions.create!(content: "p#{index}", version_number: @message.next_version_number,
                                            base_version: request.inline_base_version, proposal_comment: reply)
        end
        rejected.update!(rejected_at: Time.current)
        assert_not pending.selectable?
        assert_equal [ request.inline_base_version ], @message.comment_versions.selectable.to_a

        [ pending, rejected ].each { |proposal| proposal.proposal_comment.destroy! }
        assert_equal [ request.inline_base_version ], @message.comment_versions.reload.to_a
      end

      test "inline_threads_for groups the visible thread comments by message" do
        first = thread_comment
        second = thread_comment(inline_anchor: "p1:ffffffff")
        other = @creative.comments.create!(content: "plain", user: @agent, topic: @topic, skip_dispatch: true)

        assert_equal({ @message.id => [ first, second ] }, Comment.inline_threads_for([ @message, other ], user: @user))
        assert_equal({ @message.id => [ first, second ] }, Comment.inline_threads_for([ @message ]))
        assert_equal({}, Comment.inline_threads_for([]))
      end

      test "inline threads are their own agent turn" do
        comment = thread_comment
        assert_equal [ comment.id ], Comment.own_turn_message_ids([ comment.id, @message.id ])
      end

      test "a thread comment is broadcast into its message, not the main list, and skips unread badges" do
        badge_refreshes = 0
        broadcasts = Comment.stub(:broadcast_badges_later, ->(_creative) { badge_refreshes += 1 }) do
          stream_broadcasts do
            thread_comment
            assert_equal 0, badge_refreshes
            @creative.comments.create!(content: "main", user: @user, topic: @topic, skip_dispatch: true)
          end
        end

        assert_equal [ [ "append", "inline_threads_#{@message.id}" ], [ "append", "comments-list" ] ], broadcasts
        assert_equal 1, badge_refreshes
      end

      test "broadcast_refresh_later re-renders a public message only" do
        secret = @creative.comments.create!(content: "secret", user: @user, private: true)
        broadcasts = stream_broadcasts do
          @message.broadcast_refresh_later
          secret.broadcast_refresh_later
        end

        assert_equal [ [ "replace", ActionView::RecordIdentifier.dom_id(@message) ] ], broadcasts
      end

      test "deleting the message deletes its threads" do
        comment = thread_comment
        @message.destroy!
        assert_not Comment.exists?(comment.id)
      end

      test "proposal state follows the message" do
        request = thread_comment(review_type: nil)
        base = request.inline_base_version
        reply = @creative.comments.create!(content: "- a\n- c", user: @agent, skip_dispatch: true, **request.inline_reply_attributes)
        proposal = @message.comment_versions.create!(content: "- a\n- c", version_number: 2, review_comment: request,
                                                     base_version: base, proposal_comment: reply)
        plain = @message.comment_versions.create!(content: "x", version_number: 3)

        assert proposal.proposal?
        assert_not plain.proposal?
        assert_equal [ proposal ], @message.comment_versions.proposals.to_a
        assert_equal proposal, reply.proposed_version
        assert_equal :pending, proposal.proposal_state

        @message.update_columns(content: "edited by hand")
        assert_equal :stale, proposal.reload.proposal_state

        @message.update_columns(content: base.content, selected_version_id: plain.id)
        assert_equal :stale, proposal.reload.proposal_state

        proposal.update!(rejected_at: Time.current)
        assert proposal.rejected?
        assert_equal :rejected, proposal.proposal_state

        proposal.update!(applied_at: Time.current)
        assert proposal.applied?
        assert_not proposal.stale?
        assert_equal :applied, proposal.proposal_state

        reply.destroy!
        assert_nil proposal.reload.proposal_comment_id
        assert proposal.selectable?
      end
    end
  end
end
