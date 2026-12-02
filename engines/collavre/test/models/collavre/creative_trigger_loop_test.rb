# frozen_string_literal: true

require "test_helper"

module Collavre
  # Loops run per topic: a keep loop in one topic and a (legacy) Drop Trigger
  # loop in another topic of the same creative are independent.
  class CreativeTriggerLoopTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @parent = Creative.create!(user: @user, description: "Container")
      @child = Creative.create!(user: @user, description: "Child")
      Creative.where(id: @child.id).update_all(parent_id: @parent.id)
      @child.reload
      @main = @child.main_topic
      @drop = @child.topics.create!(name: "Drop Trigger", user: @user)
      @keep = seed_loop!(@child, TriggerLoopConfig.build(@main.id, source: "keep", state: "running"))
      @drop_loop = seed_loop!(@child, TriggerLoopConfig.build(@drop.id, state: "paused"))
    end

    test "keep questions are answered per topic" do
      assert @child.keep_loop?(topic: @main)
      assert_not @child.keep_loop?(topic: @drop)
      assert_not @child.keep_loop?(topic: nil)
      assert @child.trigger_loop_enabled?(topic: @drop)
      assert_not @child.trigger_loop_enabled?(topic: @child.topics.create!(name: "Quiet", user: @user))
      assert_equal @child, @child.trigger_loop_context(topic: @main)
      assert_equal @parent, @child.trigger_loop_context(topic: @drop)
    end

    test "a parentless rule loop evaluates against the creative itself" do
      root = Creative.create!(user: @user, description: "Root")
      seed_loop!(root, TriggerLoopConfig.build(root.main_topic.id, source: "rule", state: "running"))
      assert_equal root, root.trigger_loop_context(topic: root.main_topic)
    end

    test "status reads the topic's loop or the creative's primary loop" do
      assert_equal @keep, @child.trigger_loop_status
      assert_equal @drop_loop, @child.trigger_loop_status(topic: @drop)
      assert_equal @keep, @child.trigger_loop_status(topic: @main.id)
      assert_nil @child.trigger_loop_status(topic: @child.topics.create!(name: "Quiet", user: @user))
    end

    test "control target follows the origin's keep loop in the topic" do
      shell = Creative.create!(user: @user, origin: @child)
      assert_equal @child, shell.trigger_loop_control_target
      assert_equal @child, shell.trigger_loop_control_target(topic: @main)
      assert_equal shell, shell.trigger_loop_control_target(topic: @drop)

      LoopState.clear!(@child, topic: @main)
      assert_equal shell, shell.trigger_loop_control_target
    end

    test "trigger loop tasks are matched against the task's topic loop" do
      task = Task.new(creative: @child, topic_id: @drop.id, trigger_event_name: "comment_created",
                      trigger_event_payload: { "comment" => { "id" => 1 } })
      assert @child.trigger_loop_task?(task)
      task.topic_id = @main.id
      assert_not @child.trigger_loop_task?(task)
    end

    test "a rule loop counts only its own agent's current turn, advanced by each continuation" do
      agent, other = users(:ai_bot), users(:two)
      topic = @child.topics.create!(name: "Rule", user: @user)
      start = @child.comments.create!(topic: topic, user: @user, content: "Start", skip_dispatch: true)
      seed_loop!(@child, TriggerLoopConfig.build(topic.id, source: "rule", state: "running", agent_id: agent.id,
        start_comment_id: start.id, current_comment_id: start.id))
      unrelated = @child.comments.create!(topic: topic, user: @user, content: "@Other: help", skip_dispatch: true)
      turn = ->(user, comment) { Task.new(creative: @child, agent: user, topic_id: topic.id,
        trigger_event_name: "comment_created", trigger_event_payload: { "comment" => { "id" => comment.id } }) }

      assert @child.trigger_loop_task?(turn.call(agent, start))
      assert_not @child.trigger_loop_task?(turn.call(other, start))
      assert_not @child.trigger_loop_task?(turn.call(agent, unrelated))

      continuation = @child.comments.create!(topic: topic, user: @user, content: "Continue",
        loop_continuation: true, skip_dispatch: true)

      assert_equal continuation.id, LoopState.current_comment_id(@child, topic: topic)
      assert @child.trigger_loop_task?(turn.call(agent, continuation))
      assert_not @child.trigger_loop_task?(turn.call(agent, start))
    end

    test "rule loop turns dispatch to the saved agent by id, other comments by mention" do
      agent = users(:ai_bot)
      topic = @child.topics.create!(name: "Rule", user: @user)
      start = @child.comments.create!(topic: topic, user: @user, content: "Start", skip_dispatch: true)
      seed_loop!(@child, TriggerLoopConfig.build(topic.id, source: "rule", state: "running", agent_id: agent.id,
        start_comment_id: start.id, current_comment_id: start.id))
      continuation = @child.comments.create!(topic: topic, user: @user, content: "@Renamed: go on",
        loop_continuation: true, skip_dispatch: true)
      unrelated = @child.comments.create!(topic: topic, user: @user, content: "Note", skip_dispatch: true)

      assert_equal [ { id: agent.id } ], continuation.dispatch_payload[:chat][:mentioned_users]
      assert_nil unrelated.dispatch_payload[:chat][:mentioned_users]
    end
  end
end
