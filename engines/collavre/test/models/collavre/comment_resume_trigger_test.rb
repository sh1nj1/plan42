# frozen_string_literal: true

require "test_helper"

module Collavre
  class CommentResumeTriggerTest < ActiveSupport::TestCase
    setup do
      @human = users(:one)
      @ai_bot = users(:ai_bot)
      @ai_bot.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)

      @parent = Creative.create!(
        description: "Parent with trigger",
        user: @human,
        data: {
          "trigger" => {
            "on_child_enter" => true
          }
        }
      )
      CreativeShare.create!(creative: @parent, user: @ai_bot, permission: :write)

      @child = Creative.create!(
        description: "Child task",
        user: @human
      )
      Creative.where(id: @child.id).update_all(parent_id: @parent.id)
      @child.reload

      @topic = @child.topics.create!(name: "Drop Trigger", user: @human)

      seed_loop!(@child, {
        "state" => "awaiting_user",
        "current_iteration" => 2,
        "max_iterations" => 10,
        "trigger_topic_id" => @topic.id
      })
    end

    test "rejected keep reply resume enqueue retains the awaiting turn" do
      CreativeShare.create!(creative: @child, user: @ai_bot, permission: :feedback)
      update_loop { |config| config.merge!("source" => "keep", "agent_id" => @ai_bot.id) }
      before = loop_snapshot
      AiAgentJob.stub(:perform_later, false) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Continue", topic: @topic, user: @human)
        end
      end
      assert_equal before, loop_snapshot
    end

    test "failed keep reply resume preserves awaiting state and can retry" do
      update_loop { |config| config["source"] = "keep" }
      previous = loop_snapshot
      SystemEvents::Dispatcher.stub(:dispatch, ->(*) { raise "dispatch failed" }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Continue", topic: @topic, user: @human)
        end
      end
      assert_equal previous, loop_snapshot
      SystemEvents::Dispatcher.stub(:dispatch, [ @ai_bot ]) do
        assert_difference -> { @child.comments.count }, 2 do
          @child.comments.create!(content: "Try again", topic: @topic, user: @human)
        end
      end
      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    test "failed reply continuation creation rolls back its claim" do
      previous = loop_snapshot
      reply = @child.comments.create!(content: "Continue", topic: @topic, user: @human, skip_dispatch: true)
      reply.stub(:create_loop_resume, ->(*) { raise "creation failed" }) do
        assert_no_difference -> { @child.comments.count } do
          reply.send(:resume_trigger_loop_if_awaiting)
        end
      end
      assert_equal previous, loop_snapshot
    end

    test "a reply to an awaiting rule loop dispatches only the loop continuation" do
      collaborator = users(:two)
      CreativeShare.create!(creative: @child, user: @ai_bot, permission: :feedback)
      update_loop do |config|
        config.merge!("source" => "rule", "agent_id" => @ai_bot.id, "current_comment_id" => 999,
          "workspace_user_id" => collaborator.id)
      end
      payloads = []

      SystemEvents::Dispatcher.stub(:dispatch, ->(_name, payload, **) { payloads << payload; [ @ai_bot ] }) do
        @child.comments.create!(content: "@Someone else: go ahead", topic_id: @topic.id, user: @human)
      end

      resume = @child.comments.order(:id).last
      assert_equal [ resume.id ], payloads.map { |payload| payload.dig(:comment, :id) }
      assert_equal collaborator.id, payloads.first[:workspace_user_id]
      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    test "a rule loop reply is not resumed again after the loop moved on" do
      CreativeShare.create!(creative: @child, user: @ai_bot, permission: :feedback)
      update_loop { |config| config.merge!("source" => "rule", "agent_id" => @ai_bot.id) }
      reply = @child.comments.build(content: "Continue", topic_id: @topic.id, user: @human)
      test = self
      # The loop moves on after the reply's dispatch check saw it awaiting.
      reply.define_singleton_method(:blocked_keep_reply?) do
        super().tap { |blocked| test.send(:update_loop) { |config| config["control_version"] = 5 } if blocked }
      end

      SystemEvents::Dispatcher.stub(:dispatch, ->(*) { test.flunk "a blocked rule reply must not dispatch" }) { reply.save! }
      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "human comment in trigger topic resumes awaiting_user loop" do
      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [ @ai_bot ] }) do
        assert_difference -> { @child.comments.count }, 2 do
          # 1 = the human comment itself, 2 = the auto-posted resume instruction
          @child.comments.create!(
            content: "Approved, go ahead",
            topic_id: @topic.id,
            user: @human
          )
        end
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
      resume_comment = @child.comments.order(:created_at).last
      assert_includes resume_comment.content, "@#{@ai_bot.name}:"
      assert_includes resume_comment.content, "🔄"
    end

    test "private comment does not resume a drop loop" do
      SystemEvents::Dispatcher.stub(:dispatch, ->(*) { flunk "Private input must not dispatch" }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Private approval", topic: @topic, user: @human, private: true)
        end
      end
      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "dispatch-suppressed human comment does not resume awaiting_user loop" do
      SystemEvents::Dispatcher.stub(:dispatch, ->(*) { flunk "Suppressed comment dispatched" }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Synthetic instruction", topic: @topic,
            user: @human, skip_dispatch: true)
        end
      end
      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    # An approval surface (approve button / approved label = action payload) is a
    # human decision surface, not a "user resumed" signal. Even authored by a
    # human, it must not resume the loop — otherwise the auto-posted @agent
    # resume turn would carry the approval message into the agent's history,
    # routing around the dispatch-seam filter.
    test "human-authored approval-action comment does not resume awaiting_user loop" do
      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          # only the comment itself; NO auto-posted resume instruction
          @child.comments.create!(
            content: "Approve tool?",
            topic_id: @topic.id,
            user: @human,
            approver: @human,
            action: JSON.generate("action" => "execute_tool", "tool_name" => "write_file")
          )
        end
      end

      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "AI comment does not resume awaiting_user loop" do
      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(
            content: "Still waiting for user",
            topic_id: @topic.id,
            user: @ai_bot
          )
        end
      end

      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "human comment in different topic does not resume loop" do
      other_topic = @child.topics.create!(name: "General", user: @human)

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(
            content: "Some unrelated comment",
            topic_id: other_topic.id,
            user: @human
          )
        end
      end

      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "human comment does not resume when loop is in running state" do
      update_loop { |config| config["state"] = "running" }

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(
            content: "Some comment",
            topic_id: @topic.id,
            user: @human
          )
        end
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end
    test "comment on creative without awaiting loop skips the lock and writes nothing" do
      LoopState.clear!(@child, topic: @topic)
      comment = create_comment_without_callbacks(@topic)

      sql = capture_sql { comment.send(:resume_trigger_loop_if_awaiting) }

      assert_equal 1, sql.size, "expected only the precheck read, got: #{sql.inspect}"
      assert_match(/\ASELECT/i, sql.first)
      assert_nil loop_config(@child)
    end

    test "awaiting loop in another topic is rejected before taking the lock" do
      other_topic = @child.topics.create!(name: "General", user: @human)
      comment = create_comment_without_callbacks(other_topic)

      sql = capture_sql { comment.send(:resume_trigger_loop_if_awaiting) }

      assert_equal 1, sql.size, "expected only the precheck read, got: #{sql.inspect}"
      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "awaiting loop without a recorded trigger topic resumes only from the topic it runs in" do
      LoopState.clear!(@child, topic: @topic)
      seed_loop!(@child, { "state" => "awaiting_user", "current_iteration" => 2, "max_iterations" => 10 })
      main_topic = @child.main_topic
      other_topic = @child.topics.create!(name: "General", user: @human)

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Elsewhere", topic_id: other_topic.id, user: @human)
        end
        assert_equal "awaiting_user", loop_config(@child, topic: main_topic)["state"]

        assert_difference -> { @child.comments.count }, 2 do
          @child.comments.create!(content: "Go on", topic_id: main_topic.id, user: @human)
        end
      end

      assert_equal "running", loop_config(@child, topic: main_topic)["state"]
    end

    test "precheck reads fresh state instead of the in-memory creative" do
      update_loop { |config| config["state"] = "running" }
      comment = create_comment_without_callbacks(@topic)
      comment.creative # load the creative while the loop is still running
      # The loop moves to awaiting_user after the comment's creative was
      # loaded; the precheck must read the loop fresh.
      LoopState.update!(Creative.find(@child.id), topic: @topic) { |config| config["state"] = "awaiting_user" }

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [ @ai_bot ] }) do
        assert_difference -> { @child.comments.count }, 1 do
          comment.send(:resume_trigger_loop_if_awaiting)
        end
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    test "state change between precheck and lock is re-checked under the lock" do
      comment = create_comment_without_callbacks(@topic)
      topic = @topic
      # Simulate a concurrent resume committing after the lock-free precheck
      # but before this comment acquires the row lock.
      creative = comment.creative
      creative.define_singleton_method(:with_lock) do |*args, &block|
        LoopState.update!(Creative.find(id), topic: topic) { |config| config["state"] = "running" }
        super(*args, &block)
      end

      assert_no_difference -> { @child.comments.count } do
        comment.send(:resume_trigger_loop_if_awaiting)
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
      assert_equal 2, loop_config(@child, topic: @topic)["current_iteration"]
    end

    test "second human comment after a resume does not resume again" do
      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 3 do
          # first: comment + resume instruction; second: only the comment
          @child.comments.create!(content: "First", topic_id: @topic.id, user: @human)
          @child.comments.create!(content: "Second", topic_id: @topic.id, user: @human)
        end
      end

      resume_comments = @child.comments.where("content LIKE ?", "%🔄%")
      assert_equal 1, resume_comments.count
      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    test "resume falls back to default iteration and max when the loop omits them" do
      update_loop { |config| config.except!("current_iteration", "max_iterations") }

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [ @ai_bot ] }) do
        @child.comments.create!(content: "Continue", topic_id: @topic.id, user: @human)
      end

      expected = I18n.t("collavre.trigger_loop.user_resumed", iteration: 0, max: 10)
      assert_equal "@#{@ai_bot.name}: #{expected}", @child.comments.order(:id).last.content
    end

    test "a legacy drop loop still resumes after its parent's drop flag is gone" do
      @parent.update!(data: {})

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [ @ai_bot ] }) do
        assert_difference -> { @child.comments.count }, 2 do
          @child.comments.create!(content: "Continue", topic_id: @topic.id, user: @human)
        end
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    test "resume moves the loop to running without posting when no AI agent can write" do
      CreativeShare.where(creative: @parent, user: @ai_bot).delete_all

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Continue", topic_id: @topic.id, user: @human)
        end
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    test "comment without a user does not read the creative" do
      comment = create_comment_without_callbacks(@topic)
      comment.user_id = nil

      assert_empty capture_sql { comment.send(:resume_trigger_loop_if_awaiting) }
      assert_equal "awaiting_user", loop_config(@child, topic: @topic)["state"]
    end

    test "precheck failure is logged instead of raised" do
      comment = create_comment_without_callbacks(@topic)
      logged = []

      Rails.logger.stub(:error, ->(msg) { logged << msg }) do
        LoopRun.stub(:live, ->(*) { raise ActiveRecord::StatementInvalid, "boom" }) do
          assert_nothing_raised { comment.send(:resume_trigger_loop_if_awaiting) }
        end
      end

      assert(logged.any? { |m| m.include?("resume_trigger_loop_if_awaiting") && m.include?("boom") })
    end

    test "creative row gone before the precheck is treated as not awaiting" do
      comment = create_comment_without_callbacks(@topic)

      assert_not comment.send(:trigger_loop_resumable?, nil)
    end

    test "comment whose user record is missing still resumes as a non-AI author" do
      comment = create_comment_without_callbacks(@topic)
      comment.define_singleton_method(:user) { nil }

      assert comment.send(:trigger_loop_resume_candidate?)
    end

    test "resume on a root creative moves the loop to running without posting" do
      Creative.where(id: @child.id).update_all(parent_id: nil)
      @child.reload

      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        assert_difference -> { @child.comments.count }, 1 do
          @child.comments.create!(content: "Continue", topic_id: @topic.id, user: @human)
        end
      end

      assert_equal "running", loop_config(@child, topic: @topic)["state"]
    end

    private

    def update_loop(&block)
      LoopState.update!(@child, topic: @topic) { |config| block.call(config) }
    end

    # The topic's live loop: its config and row identity.
    def loop_snapshot
      run = live_loop_run(@child, topic: @topic)
      [ run&.id, run&.config ]
    end

    def create_comment_without_callbacks(topic)
      SystemEvents::Dispatcher.stub(:dispatch, ->(*_args) { [] }) do
        @child.comments.create!(content: "Hello", topic_id: topic.id, user: @human, skip_dispatch: true)
      end
    end

    def capture_sql
      queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      queries
    end
  end
end
