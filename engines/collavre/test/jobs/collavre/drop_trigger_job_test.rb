# frozen_string_literal: true

require "test_helper"

module Collavre
  class DropTriggerJobTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    def dispatch_outcome(agents)
      Workflow::DispatchOutcome.new(agents: agents, workflow_execution_id: nil, reason: nil)
    end

    setup do
      @owner = users(:one)
      @ai_bot = users(:ai_bot)
      Current.session = OpenStruct.new(user: @owner)

      perform_enqueued_jobs do
        @parent = Creative.create!(user: @owner, description: "Trigger Parent", data: { "trigger" => { "on_child_enter" => true } })
        @child = Creative.create!(user: @owner, description: "Dropped Child")
        CreativeShare.create!(creative: @parent, user: @ai_bot, permission: :write)
      end
    end

    teardown do
      Current.reset
    end

    test "drop never dispatches or creates a trigger comment while keep owns the slot" do
      topic = drop_trigger_topic
      %w[running pending_verification].each do |state|
        config = seed_loop!(@child, TriggerLoopConfig.build(topic.id, source: "keep", state: state))
        SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*) { flunk "active keep must block drop dispatch" }) do
          assert_no_difference -> { @child.comments.count } do
            DropTriggerJob.perform_now(@parent.id, @child.id)
          end
        end
        assert_equal config, loop_config(@child, topic: topic)
      end
    end

    test "drop runs independently of a keep loop in another topic" do
      %w[running completed].each do |state|
        main = @child.main_topic
        keep = seed_loop!(@child, TriggerLoopConfig.build(main.id, source: "keep", state: state, goal: "Keep goal"))
        dispatched = []
        dispatcher = ->(_event, payload, **) { dispatched << payload.deep_stringify_keys.dig("comment", "id"); dispatch_outcome([ @ai_bot ]) }
        SystemEvents::Dispatcher.stub(:dispatch_with_outcome, dispatcher) do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
        topic = @child.topics.find_by!(name: DropTriggerJob::DROP_TRIGGER_TOPIC_NAME)
        drop = loop_config(@child, topic: topic)
        assert_equal "running", drop["state"]
        assert_nil drop["source"]
        assert_equal topic.id, drop["trigger_topic_id"]
        assert_equal @child.comments.where(topic_id: topic.id).order(:id).last.id, dispatched.last.to_i
        assert_equal keep, loop_config(@child, topic: main)
        LoopState.clear!(@child, topic: topic)
      end
    end

    test "replacement drop uses a fresh comment and retries that generation" do
      dispatched = []
      dispatcher = ->(_event, payload, **) { dispatched << payload.deep_stringify_keys.dig("comment", "id"); dispatch_outcome([ @ai_bot ]) }
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, dispatcher) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
        old = @child.comments.order(:id).last
        Task.create!(name: "Old drop", status: "done", creative: @child, topic_id: old.topic_id,
                     agent: @ai_bot, trigger_event_payload: { "comment" => { "id" => old.id } })
        topic = Topic.find(old.topic_id)
        seed_loop!(@child, TriggerLoopConfig.build(topic.id, source: "keep", state: "completed"))
        DropTriggerJob.perform_now(@parent.id, @child.id)
        fresh = @child.comments.order(:id).last
        refute_equal old.id, fresh.id
        assert_equal fresh.id, loop_config(@child, topic: topic)["start_comment_id"]
        assert_equal fresh.id, dispatched.last.to_i
        assert_no_difference -> { @child.comments.count } do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
        assert_equal fresh.id, dispatched.last.to_i
      end
    end

    test "drop startup replaces inactive keep state and stays idempotent" do
      topic = drop_trigger_topic
      %w[completed max_reached stuck paused awaiting_user idle].each do |state|
        seed_loop!(@child, TriggerLoopConfig.build(topic.id, source: "keep", state: state, goal: "Old goal"))
        job = DropTriggerJob.new
        job.send(:initialize_trigger_loop, @child, topic)
        loop_data = loop_config(@child, topic: topic)
        assert_equal "running", loop_data["state"]
        assert_equal topic.id, loop_data["trigger_topic_id"]
        refute @child.keep_loop?(topic: topic)
        assert_nil loop_data["goal"]
        job.send(:initialize_trigger_loop, @child, topic)
        assert_equal loop_data, loop_config(@child, topic: topic)
      end
    end

    test "drop startup preserves active keep loops" do
      %w[running pending_verification].each do |state|
        existing = seed_loop!(@child, TriggerLoopConfig.build(@child.main_topic.id, source: "keep", state: state, goal: "Active goal"))
        DropTriggerJob.new.send(:initialize_trigger_loop, @child, @child.main_topic)
        assert_equal existing, loop_config(@child, topic: @child.main_topic)
      end
    end

    test "stale loop initialization preserves committed type and metadata" do
      stale = Creative.find(@child.id)
      latest = { "kind" => "project", "context_ids" => [ @parent.id ] }
      Creative.where(id: @child.id).update_all(data: latest)
      topic = @child.main_topic

      DropTriggerJob.new.send(:initialize_trigger_loop, stale, topic)

      assert_equal latest, @child.reload.data
      assert_equal "project", @child.creative_type
      assert_equal "running", loop_config(@child, topic: topic)["state"]
      assert_equal topic.id, loop_config(@child, topic: topic)["trigger_topic_id"]
    end

    test "stale initialization does not reset an already initialized loop" do
      stale = Creative.find(@child.id)
      latest = { "kind" => "project" }
      Creative.where(id: @child.id).update_all(data: latest)
      existing = seed_loop!(@child, { "state" => "paused", "current_iteration" => 7 }, topic: @child.main_topic)

      DropTriggerJob.new.send(:initialize_trigger_loop, stale, @child.main_topic)

      assert_equal latest, @child.reload.data
      assert_equal existing, loop_config(@child, topic: @child.main_topic)
    end

    test "creates trigger topic and comment on child creative" do
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        assert_difference -> { @child.comments.count }, 1 do
          assert_difference -> { @child.topics.count }, 1 do
            DropTriggerJob.perform_now(@parent.id, @child.id)
          end
        end
      end

      topic = @child.topics.find_by(name: "Drop Trigger")
      assert topic, "Drop Trigger topic should be created on child"

      comment = @child.comments.last
      assert_includes comment.content, "@#{@ai_bot.name}:"
      assert_includes comment.content, @child.creative_snippet
    end

    test "dispatches exactly once via explicit call, not callback" do
      dispatch_calls = []
      dispatcher = ->(*args, **options) { dispatch_calls << [ args, options ]; dispatch_outcome([ @ai_bot ]) }

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, dispatcher) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      # Dispatch should be called exactly once:
      # - after_create_commit callback is suppressed (skip_dispatch: true)
      # - Job dispatches explicitly in Step 3
      assert_equal 1, dispatch_calls.size, "Should dispatch exactly once (job only, not callback)"
      assert_equal "drop_trigger", dispatch_calls.first.last[:source]
    end

    test "reuses existing Drop Trigger topic" do
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      assert_no_difference -> { @child.topics.count } do
        SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end
    end

    test "does not initialize a trigger loop after its topic moves" do
      topic = @child.topics.create!(name: DropTriggerJob::DROP_TRIGGER_TOPIC_NAME, user: @owner)
      dispatched = false

      Orchestration::TopicSlot.stub(:lock_matches_context?, false) do
        SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatched = true; dispatch_outcome([ @ai_bot ]) }) do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end

      assert_nil loop_config(@child, topic: topic)
      assert_nil loop_config(@child)
      assert_empty @child.comments.where(topic_id: topic.id)
      refute dispatched
    end

    test "finds existing comment and retries dispatch on retry" do
      # First run: create comment, dispatch fails
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { raise "dispatch error" }) do
        assert_raises(RuntimeError) do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end

      comment_count = @child.comments.count
      assert_operator comment_count, :>, 0, "Comment should be created even if dispatch fails"

      # Second run (retry): finds existing comment, retries dispatch successfully
      dispatch_calls = []
      dispatcher = ->(*args) { dispatch_calls << args; dispatch_outcome([ @ai_bot ]) }

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, dispatcher) do
        assert_no_difference -> { @child.comments.count } do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end

      assert_equal 1, dispatch_calls.size, "Should retry dispatch for existing comment"
    end

    test "skips dispatch when task already exists for comment" do
      dispatched = false
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatched = true; dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end
      assert dispatched, "First run should dispatch"

      # Create a Task matching this comment
      comment = @child.comments.last
      topic = @child.topics.find_by(name: "Drop Trigger")
      Task.create!(
        name: "Response to comment_created",
        status: "running",
        trigger_event_name: "comment_created",
        trigger_event_payload: { "comment" => { "id" => comment.id } },
        agent_id: @ai_bot.id,
        creative_id: @child.id,
        topic_id: topic.id
      )

      dispatched = false
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatched = true; dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end
      refute dispatched, "Should skip dispatch when Task already exists"
    end

    test "retries dispatch when existing task is cancelled" do
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      comment = @child.comments.last
      topic = @child.topics.find_by(name: "Drop Trigger")
      Task.create!(
        name: "Response to comment_created",
        status: "cancelled",
        trigger_event_name: "comment_created",
        trigger_event_payload: { "comment" => { "id" => comment.id } },
        agent_id: @ai_bot.id,
        creative_id: @child.id,
        topic_id: topic.id
      )

      dispatched = false
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatched = true; dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end
      assert dispatched, "Should retry dispatch when only a cancelled Task exists"
    end

    test "raises DispatchFailedError when dispatch returns no agents" do
      # retry_on reschedules the job; verify the error is raised on perform_now
      # by temporarily removing retry_on behavior
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([]) }) do
        error = assert_raises(Collavre::DropTriggerJob::DispatchFailedError) do
          # perform_now bypasses retry_on wait scheduling
          job = DropTriggerJob.new(@parent.id, @child.id)
          job.perform(@parent.id, @child.id)
        end
        assert_includes error.message, "no agents"
      end
    end

    test "comment survives dispatch failure for retry" do
      # Simulate first attempt: dispatch fails
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([]) }) do
        begin
          job = DropTriggerJob.new(@parent.id, @child.id)
          job.perform(@parent.id, @child.id)
        rescue Collavre::DropTriggerJob::DispatchFailedError
          # Expected
        end
      end

      # Comment should exist for next retry attempt
      topic = @child.topics.find_by(name: "Drop Trigger")
      assert topic, "Topic should exist"
      trigger_comment = @child.comments.where(topic_id: topic.id).where.not(user_id: nil).first
      assert trigger_comment, "Trigger comment should exist for retry"

      # Simulate retry: dispatch succeeds
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        assert_no_difference -> { @child.comments.count } do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end
    end

    test "skips when parent trigger is disabled" do
      @parent.update!(data: {})

      assert_no_difference -> { Comment.count } do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end
    end

    test "posts failure notice when no AI agent found" do
      CreativeShare.where(creative: @parent, user: @ai_bot).destroy_all

      assert_difference -> { @child.comments.count }, 1 do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      comment = @child.comments.last
      assert_nil comment.user_id, "Failure notice should be a system message (user_id: nil)"
      assert_includes comment.content, "⚠️"
      assert_includes comment.content, @parent.creative_snippet
    end

    test "failure notice does not dispatch to orchestration" do
      CreativeShare.where(creative: @parent, user: @ai_bot).destroy_all
      dispatched = false
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatched = true; dispatch_outcome([]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      refute dispatched, "System notice should not trigger orchestration dispatch"
    end

    test "skips when parent creative not found" do
      assert_no_difference -> { Comment.count } do
        DropTriggerJob.perform_now(0, @child.id)
      end
    end

    test "skips when child creative not found" do
      assert_no_difference -> { Comment.count } do
        DropTriggerJob.perform_now(@parent.id, 0)
      end
    end

    test "comment mentions the AI agent for routing" do
      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      comment = @child.comments.last
      assert comment.content.start_with?("@#{@ai_bot.name}:"),
        "Comment should start with @AgentName: mention"
    end

    test "branches Drop Trigger topic from child Main when Main has messages" do
      main = @child.main_topic(fallback_user: @owner)
      original_a = @child.comments.create!(
        content: "first message",
        topic_id: main.id,
        user: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )
      original_b = @child.comments.create!(
        content: "second message",
        topic_id: main.id,
        user: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      topic = @child.topics.find_by(name: "Drop Trigger")
      assert topic, "Drop Trigger topic should be created"
      assert_equal main.id, topic.source_topic_id, "Drop Trigger should branch from Main"

      copied_contents = topic.comments.order(:created_at).pluck(:content)
      assert_includes copied_contents, original_a.content
      assert_includes copied_contents, original_b.content

      # The trigger comment is appended on top of the branched history.
      trigger_comment = topic.comments.find { |c| c.content.include?("@#{@ai_bot.name}:") }
      assert trigger_comment, "Trigger comment should still be posted into the branched topic"
    end

    test "skips other users' private comments in Main when branching" do
      other_user = users(:two)
      CreativeShare.create!(creative: @child, user: other_user, permission: :feedback)
      main = @child.main_topic(fallback_user: @owner)

      visible = @child.comments.create!(
        content: "visible to owner",
        topic_id: main.id,
        user: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )
      @child.comments.create!(
        content: "private from other user",
        topic_id: main.id,
        user: other_user,
        private: true,
        skip_default_user: true,
        skip_dispatch: true
      )

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      topic = @child.topics.find_by(name: "Drop Trigger")
      assert topic, "Drop Trigger should be created even when Main has hidden comments"
      copied_contents = topic.comments.pluck(:content)
      assert_includes copied_contents, visible.content
      refute(copied_contents.any? { |c| c.include?("private from other user") },
        "Other users' private Main comments must not leak into the branched topic")
    end

    test "skips approval prompts in Main when branching" do
      main = @child.main_topic(fallback_user: @owner)
      visible = @child.comments.create!(
        content: "ordinary history",
        topic_id: main.id,
        user: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )
      approval = @child.comments.create!(
        content: "approve this tool",
        topic_id: main.id,
        user: @ai_bot,
        approver: @owner,
        action: JSON.generate(action: "approve_tool"),
        skip_default_user: true,
        skip_dispatch: true
      )

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      topic = @child.topics.find_by(name: "Drop Trigger")
      assert topic, "Drop Trigger should be created when Main contains an approval prompt"
      copied_contents = topic.comments.pluck(:content)
      assert_includes copied_contents, visible.content
      refute_includes copied_contents, approval.content
    end

    test "skips a Main message that becomes an approval prompt after selection" do
      main = @child.main_topic(fallback_user: @owner)
      visible = @child.comments.create!(
        content: "ordinary history",
        topic_id: main.id,
        user: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )
      raced = @child.comments.create!(
        content: "changes after selection",
        topic_id: main.id,
        user: @ai_bot,
        approver: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )
      constructor = TopicBranchService.method(:new)
      mutate_after_selection = lambda do |**arguments|
        service = constructor.call(**arguments)
        branch = service.method(:call)
        service.define_singleton_method(:call) do |**options|
          raced.update!(action: JSON.generate(action: "approve_tool"))
          branch.call(**options)
        end
        service
      end

      TopicBranchService.stub(:new, mutate_after_selection) do
        SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end

      topic = @child.topics.find_by!(name: "Drop Trigger")
      copied_contents = topic.comments.pluck(:content)
      assert_includes copied_contents, visible.content
      refute_includes copied_contents, raced.content
    end

    test "branches more than MAX_BRANCH_COMMENTS Main messages without truncation" do
      main = @child.main_topic(fallback_user: @owner)
      total = TopicBranchService::MAX_BRANCH_COMMENTS + 5
      total.times do |i|
        @child.comments.create!(
          content: "msg #{i}",
          topic_id: main.id,
          user: @owner,
          skip_default_user: true,
          skip_dispatch: true
        )
      end

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      topic = @child.topics.find_by(name: "Drop Trigger")
      # Branched copies + the trigger comment appended on top.
      copied = topic.comments.where.not("content LIKE ?", "%@#{@ai_bot.name}:%").count
      assert_equal total, copied,
        "Drop Trigger must inherit the full Main history regardless of MAX_BRANCH_COMMENTS"
    end

    test "broadcasts topic creation without user_id so the owner is not auto-switched" do
      main = @child.main_topic(fallback_user: @owner)
      @child.comments.create!(
        content: "first message",
        topic_id: main.id,
        user: @owner,
        skip_default_user: true,
        skip_dispatch: true
      )

      broadcasts = []
      TopicsChannel.stub(:broadcast_to, ->(_target, payload) { broadcasts << payload }) do
        SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
          DropTriggerJob.perform_now(@parent.id, @child.id)
        end
      end

      created = broadcasts.find { |p| p[:action] == "created" }
      assert created, "Topic creation broadcast expected"
      refute created.key?(:user_id),
        "Background Drop Trigger branch must omit user_id to avoid auto-selecting the owner's open creative"
    end

    test "does not branch when child Main has no messages" do
      assert_equal 0, @child.main_topic(fallback_user: @owner).comments.count

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      topic = @child.topics.find_by(name: "Drop Trigger")
      assert topic, "Drop Trigger topic should still be created"
      assert_nil topic.source_topic_id, "Empty Main should not produce a branch link"
    end

    test "uses creative_snippet for plain text names" do
      @child.update!(description: "<p>HTML <strong>description</strong> that is very long and should be truncated</p>")

      SystemEvents::Dispatcher.stub(:dispatch_with_outcome, ->(*_args) { dispatch_outcome([ @ai_bot ]) }) do
        DropTriggerJob.perform_now(@parent.id, @child.id)
      end

      comment = @child.comments.last
      refute_includes comment.content, "<p>"
      refute_includes comment.content, "<strong>"
    end

    private

    def drop_trigger_topic
      @child.topics.find_or_create_by!(name: DropTriggerJob::DROP_TRIGGER_TOPIC_NAME) { |record| record.user = @owner }
    end
  end
end
