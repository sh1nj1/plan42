# frozen_string_literal: true

require "test_helper"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Workflow
    class InvocationTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper
      include ActiveJob::TestHelper

      teardown { ActiveJob::Base.queue_adapter = @adapter }

      setup do
        @adapter = ActiveJob::Base.queue_adapter
        ActiveJob::Base.queue_adapter = :test
        @owner, @agent = users(:one), users(:ai_bot)
        @agent.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
        @workflow = create_rule_container
        @creative = create_workflow_creative(description: "Feed", data: { "context_ids" => [ @workflow.id ] })
        @source_topic = @creative.topics.create!(name: "Feed input", user: @owner)
        CreativeShare.create!(creative: @creative, user: @agent, shared_by: @owner, permission: :feedback)
        CreativeSharesCache.find_or_create_by!(creative: @creative, user: @agent, permission: :feedback)
        @source = @creative.comments.create!(topic: @source_topic, user: @owner, content: "Article to analyze", skip_dispatch: true)
        @rule = create_workflow_rule(parent: @workflow, description: "Analyze the article and save the result.",
          handler: { "type" => "agent", "agent_ids" => [ @agent.id ] })
        @context = @source.dispatch_payload.deep_stringify_keys.merge("event_name" => "comment_created",
          "event" => SystemEvents::Envelope.root("comment_created", source: "comment_callback").to_h)
      end

      test "default Main message anchors the real AI task and keeps the input untouched" do
        execution = execute
        row = execution.admissions.first!
        message = Comment.find(row.context.dig("comment", "id"))
        assert_equal "Main", message.topic.name
        assert_equal @creative.id, message.creative_id
        assert_equal "@#{@agent.name}: #{@rule.description}", message.content
        assert_equal @owner.id, message.user_id
        assert_not message.review_message?
        assert_equal @source.id, execution.context.dig("comment", "id")
        assert_equal @source_topic.id, @source.reload.topic_id
        assert_equal @context["event"], row.context["event"]
        seen = []
        service = ->(task) { seen << task; Object.new.tap { |object| object.define_singleton_method(:call) { } } }
        Recovery.execution(execution)
        AiAgentService.stub(:new, service) { WorkflowOutboxJob.perform_now(row.id, row.reload.claim_token) }
        task = seen.fetch(0)
        assert_equal message.topic_id, task.topic_id
        assert_equal message.id, task.trigger_event_payload.dig("comment", "id")
        assert_equal execution.id, task.workflow_execution_id
        assert_equal @owner, AiAgent::TaskWorkspaceUser.resolve(task)
      end

      test "an until_done rule loop saves the human it first ran for and no AI principal" do
        @rule.update!(data: @rule.data.deep_merge("workflow_rule" => { "run" => { "mode" => "until_done" } }))
        collaborator, ai_author = users(:two), users(:three)
        ai_author.update_columns(llm_vendor: "google", llm_model: "gemini-1.5-flash")
        [ [ collaborator, collaborator.id ], [ ai_author, nil ] ].each do |author, principal|
          LoopRun.where(creative_id: @creative.id).find_each(&:archive!)
          @source.update_column(:user_id, author.id)
          @context = @source.reload.dispatch_payload.deep_stringify_keys.merge("event_name" => "comment_created",
            "event" => SystemEvents::Envelope.root("comment_created", source: "comment_callback").to_h)

          message = invocation(execute)
          config = LoopState.read(@creative, topic: message.topic)

          assert_equal [ "rule", true, principal ], [ config["source"], config.key?("workspace_user_id"), config["workspace_user_id"] ]
        end
      end

      test "mentions use admitted identities even with duplicate names and partial rejection" do
        other = users(:two)
        other.update!(name: @agent.name, llm_vendor: @agent.llm_vendor, llm_model: @agent.llm_model)
        rejected = users(:three)
        scheduler = Object.new
        decisions = [ { agent: @agent, timing: :immediate }, { agent: other, timing: :delayed, delay: 60 },
                      { agent: rejected, timing: :rejected } ]
        scheduler.define_singleton_method(:schedule) { |*, **| decisions }
        execution = nil
        assert_difference "Comment.count", 1 do
          Orchestration::Scheduler.stub(:new, scheduler) { execution = execute }
        end
        assert_equal "@#{@agent.name}: @#{other.name}: #{@rule.description}", invocation(execution).content
        assert_equal [ @agent.id, other.id ].sort, execution.admissions.pluck(:agent_id).sort
        execution.admissions.each do |row|
          assert_equal [ @agent.id, other.id ], row.context.dig("chat", "mentioned_users").pluck("id")
          assert_equal @agent.id, row.context.dig("chat", "mentioned_user", "id")
        end
        assert_no_difference [ "Comment.count", "Execution.count", "Outbox.count" ] do
          2.times { Recovery.execution(execution) }
        end
      end

      test "generated mentions do not notify same named humans or rejected agents" do
        human, rejected = users(:two), users(:three)
        human.update!(name: @agent.name)
        rejected.update!(name: @agent.name, llm_vendor: @agent.llm_vendor, llm_model: @agent.llm_model)
        [ human, rejected ].each do |recipient|
          CreativeShare.create!(creative: @creative, user: recipient, shared_by: @owner, permission: :feedback)
          CreativeSharesCache.find_or_create_by!(creative: @creative, user: recipient, permission: :feedback)
        end
        scheduler = Object.new
        decisions = [ { agent: @agent, timing: :immediate }, { agent: rejected, timing: :rejected } ]
        scheduler.define_singleton_method(:schedule) { |*, **| decisions }
        execution = nil
        assert_no_enqueued_jobs only: CommentNotificationJob do
          Orchestration::Scheduler.stub(:new, scheduler) { execution = execute }
        end
        message = invocation(execution)
        assert_equal "@#{@agent.name}: #{@rule.description}", message.content
        assert_includes message.mentioned_users, human
        assert_includes message.mentioned_users, rejected
        assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id)
        assert_empty Comment.where(quoted_comment_id: message.id)
        assert_no_enqueued_jobs only: CommentNotificationJob do
          2.times { Recovery.execution(execution) }
        end
        assert_enqueued_jobs 1, only: CommentNotificationJob do
          @creative.comments.create!(topic: message.topic, user: @owner, content: message.content, skip_dispatch: true)
        end
      end

      test "instruction in trigger topic leaves awaiting loop untouched" do
        destination = @creative.topics.find_by!(name: "Main")
        loop_data = { "state" => "awaiting_user", "trigger_topic_id" => destination.id,
                      "current_iteration" => 2, "max_iterations" => 10 }
        seed_loop!(@creative, loop_data)

        assert_difference "Comment.count", 1 do
          execution = execute
          assert_equal destination.id, invocation(execution).topic_id
          assert_equal 1, execution.admissions.count
        end
        assert_equal loop_data, loop_config(@creative, topic: destination)
      end

      test "named topic is reused and missing topics are created once" do
        configure("topic_name" => "Analysis")
        assert_difference "Topic.count", 1 do
          @execution = execute
        end
        destination = invocation(@execution).topic
        new_event!
        assert_no_difference "Topic.count" do
          assert_equal destination.id, invocation(execute).topic_id
        end
      end

      test "empty or whitespace name selects Main and surrounding whitespace is trimmed" do
        [ "", "   ", " Main " ].each do |name|
          configure("topic_name" => name)
          new_event!
          assert_equal "Main", invocation(execute).topic.name
        end
      end

      test "retry reuses the message and freezes rule text" do
        execution = execute
        original = invocation(execution)
        @rule.update!(description: "Changed after admission")
        assert_no_difference [ "Comment.count", "Execution.count", "Outbox.count" ] do
          2.times { assert_equal execution.id, execute.id }
          2.times { Recovery.execution(execution) }
        end
        assert_equal "@#{@agent.name}: Analyze the article and save the result.", original.reload.content
      end

      test "selection freezes instruction with handler and destination before admission" do
        configure("topic_name" => "Selected destination", "instruction" => "Forged metadata instruction")
        selection = Orchestration::AgentOrchestrator.prepare_selection("comment_created", @context)
        original = @rule.description
        @rule.update!(description: "Edited after selection",
          data: @rule.data.deep_merge("workflow_rule" => {
            "handler" => { "type" => "none" }, "topic_name" => "Edited destination"
          }))

        outcome = Admission.new(@context, selection).call
        execution = Execution.find(outcome.workflow_execution_id)
        assert_equal "@#{@agent.name}: #{original}", invocation(execution).content
        assert_equal "Selected destination", invocation(execution).topic.name
        assert_equal "agent", execution.handler
        assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id)
        assert_equal original, execution.rule_snapshot["instruction"]
      end

      test "rule deletion after selection seals without an invocation or outbox" do
        selection = Orchestration::AgentOrchestrator.prepare_selection("comment_created", @context)
        @rule.destroy!
        assert_no_difference [ "Comment.count", "Outbox.count", "Topic.count" ] do
          outcome = Admission.new(@context, selection).call
          execution = Execution.find(outcome.workflow_execution_id)
          assert_equal "permission_revoked", execution.reason
          assert_nil execution.context["invocation"]
        end
      end

      test "topic creation validation race reuses the concurrent winner" do
        execution = execute
        destination = invocation(execution).topic
        service = Invocation.new(execution)
        service.instance_variable_set(:@creative, @creative)
        scope = @creative.topics
        failure = ActiveRecord::RecordInvalid.new(destination)
        scope.stub(:find_or_create_by!, ->(*) { raise failure }) do
          assert_equal destination.id, service.topic.id
        end
      end

      test "outer rollback removes the message topic and execution" do
        assert_no_difference [ "Comment.count", "Topic.count", "Execution.count", "Outbox.count" ] do
          Execution.transaction do
            execute
            raise ActiveRecord::Rollback
          end
        end
      end

      test "archived History session and inbox System destinations cannot run" do
        destination = @creative.topics.create!(name: "Blocked", user: @owner, archived_at: Time.current)
        configure("topic_name" => destination.name)
        assert_blocked
        destination.update!(archived_at: nil, system_kind: "history")
        assert_blocked
        destination.update!(system_kind: nil, session_id: "external-session")
        assert_blocked
        destination.update!(session_id: nil, name: Creative::SYSTEM_TOPIC_NAME)
        @creative.update!(data: @creative.data.merge("kind" => "inbox"))
        configure("topic_name" => destination.name)
        assert_blocked
      end

      test "reserved History is rejected before creating a destination" do
        configure("topic_name" => " History ")
        assert_no_difference [ "Topic.count", "Outbox.count" ] do
          assert_blocked
        end
        assert_equal Creative::HISTORY_TOPIC_NAME, @creative.history_topic.name
      end

      test "source edits do not change admitted prompt or channel inputs" do
        execution = execute
        context = execution.admissions.first!.context
        original = @source.content
        @source.update!(content: "Edited after admission")
        2.times do
          prompt = SourceMessage.prepend_to("Instruction", context, @agent)
          assert_includes prompt, original
          assert_not_includes prompt, @source.content
          deliveries = []
          ActionCable.server.stub(:broadcast, ->(channel, data) { deliveries << data }) do
            AiAgent::ClaudeChannelAdapter.new(agent: @agent, context: context).deliver
          end
          assert_includes deliveries.first.fetch(:comment)[:content], original
          assert_not_includes deliveries.first.fetch(:comment)[:content], @source.content
        end
        @source.update!(private: true)
        assert_equal "Instruction", SourceMessage.prepend_to("Instruction", context, @agent)
      end

      test "destination archive or movement after admission invalidates the fixed anchor" do
        execution = execute
        row = execution.admissions.first!
        topic = invocation(execution).topic
        topic.update!(archived_at: Time.current)
        assert_equal "scope_changed", Safety.new(execution.reload).reason
        topic.update!(archived_at: nil, name: "Moved execution", creative: create_workflow_creative(description: "Other"))
        assert_equal "scope_changed", Safety.new(execution.reload).reason
        assert_not TaskAdmission.permitted?(row.context, @agent)
      end

      test "source withdrawal and invocation withdrawal both stop admitted tasks" do
        execution = execute
        row = execution.admissions.first!
        task = Task.create!(name: "Pending", agent: @agent, creative: @creative,
          topic_id: row.context.dig("topic", "id"), status: "queued",
          workflow_execution_id: execution.id, trigger_event_name: "comment_created", trigger_event_payload: row.context)
        @source.update!(private: true)
        assert_equal "cancelled", task.reload.status
        assert_equal "permission_revoked", task.workflow_stop_reason
        @source.update!(private: false)
        invocation(execution).update!(private: true)
        assert_equal "permission_revoked", Safety.new(execution.reload).reason
      end

      test "destination scheduling quota is used while routing remains source scoped" do
        destination = @creative.main_topic
        OrchestratorPolicy.create!(policy_type: "scheduling", scope_type: "Topic", scope_id: destination.id,
          priority: 100, config: { "daily_token_limit" => 0 })
        assert_no_difference "Comment.count" do
          assert_equal "scheduler_rejected", execute.reason
        end
      end

      test "rule mentions are content and do not widen designated responders" do
        @rule.update!(description: "@Another agent: analyze this")
        execution = execute
        assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id)
        assert_equal [ @agent.id ], execution.admissions.first.context.dig("chat", "mentioned_users").pluck("id")
        assert_equal 1, Execution.count
      end

      test "authorized source reaches the actual trigger prompt and forged or private source does not" do
        execution = execute
        context = execution.admissions.first!.context
        message = invocation(execution)
        messages = AiAgent::MessageBuilder.new(agent: @agent, context: context, original_comment: message).build[:messages]
        prompt = messages.find { |item| item[:kind] == :trigger }[:parts].filter_map { |part| part[:text] }.join
        assert_includes prompt, @source.content
        assert_includes prompt, "comment_id=#{@source.id}"
        assert_includes prompt, @rule.description
        assert_equal "Instruction", SourceMessage.prepend_to("Instruction", {}, @agent)
        @source.update!(private: true)
        assert_equal "Instruction", SourceMessage.prepend_to("Instruction", context, @agent)
      end

      test "source images reach the trigger only while the admitted source is authorized" do
        @source.images.attach(io: StringIO.new(Base64.decode64(
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )), filename: "source.png", content_type: "image/png")
        @source.update!(content: "")
        @context["comment"]["content"] = ""
        execution = execute
        context = execution.admissions.first!.context
        message = invocation(execution)
        images = lambda do |payload, agent = @agent|
          messages = AiAgent::MessageBuilder.new(agent: agent, context: payload, original_comment: message).build[:messages]
          messages.find { |item| item[:kind] == :trigger }[:parts].filter_map { |part| part[:image] }
        end
        2.times { assert_equal @source.images.map(&:blob), images.call(context) }
        assert_empty images.call(context.deep_merge("comment" => { "id" => @source.id }))
        assert_empty images.call(context, users(:two))
        @source.update!(private: true)
        assert_empty images.call(context)
        @source.update!(private: false, topic: @creative.main_topic)
        assert_empty images.call(context)
        @source.destroy!
        assert_empty images.call(context)
      end

      test "frozen source links supply authorized referenced context" do
        @agent.define_singleton_method(:creative_children_level) { 2 }
        linked = create_workflow_creative(description: "Linked project contents")
        CreativeShare.create!(creative: linked, user: @agent, shared_by: @owner, permission: :read)
        CreativeSharesCache.find_or_create_by!(creative: linked, user: @agent, permission: :read)
        child = create_workflow_creative(parent: linked, description: "Linked child contents")
        CreativeSharesCache.find_or_create_by!(creative: child, user: @agent, permission: :read)
        Current.user = @agent
        @source.update!(content: "[Project](/creatives/#{linked.id})")
        @context["comment"]["content"] = @source.content
        execution = execute
        context = execution.admissions.first!.context
        @source.update!(content: "Edited without the link")
        references = lambda do |payload = context|
          AiAgent::MessageBuilder.new(agent: @agent, context: payload, original_comment: invocation(execution))
            .build[:messages].select { |item| item[:kind] == :referenced_creative }
        end
        2.times do
          text = references.call.flat_map { |item| item[:parts] }.pluck(:text).join
          assert_includes text, linked.description
          assert_includes text, child.description
        end
        assert_empty references.call(context.deep_merge("comment" => { "id" => @source.id }))
        @source.update!(private: true)
        assert_empty references.call
        @source.update!(private: false)
        CreativeShare.where(creative: linked, user: @agent).destroy_all
        CreativeSharesCache.where(creative: linked, user: @agent).delete_all
        assert_empty references.call
      end

      test "same topic source is excluded before history limiting" do
        @agent.define_singleton_method(:chat_history_limit) { 1 }
        topic = @creative.main_topic
        older = @creative.comments.create!(topic: topic, user: @owner, content: "Older conversation", skip_dispatch: true,
          created_at: 1.hour.ago)
        @source.update!(topic: topic)
        @context.merge!(@source.dispatch_payload.deep_stringify_keys)
        execution = execute
        context = execution.admissions.first!.context
        result = AiAgent::MessageBuilder.new(agent: @agent, context: context, original_comment: invocation(execution)).build
        history = result[:messages].select { |item| item[:kind] == :chat_history }
        assert_equal [ older.id ], history.pluck(:comment_id)
        text = result[:messages].flat_map { |item| item[:parts] }.filter_map { |part| part[:text] }.join
        assert_equal 1, text.scan(@source.content).size
        assert_not result[:first_message]
        older.destroy!
        result = AiAgent::MessageBuilder.new(agent: @agent, context: context, original_comment: invocation(execution)).build
        assert_empty result[:messages].select { |item| item[:kind] == :chat_history }
        assert result[:first_message]
      end

      test "channel dispatch receives source context along with the visible rule instruction" do
        execution = execute
        context = execution.admissions.first!.context
        deliveries = []
        ActionCable.server.stub(:broadcast, ->(channel, data) { deliveries << data }) do
          AiAgent::ClaudeChannelAdapter.new(agent: @agent, context: context).deliver
        end
        message = deliveries.first.fetch(:comment)
        assert_equal invocation(execution).id, message[:id]
        assert_includes message[:content], @source.content
        assert_includes message[:content], @rule.description
        assert_includes message[:content], "comment_id=#{@source.id}"
      end

      test "cross topic continuation keeps the chain and once per rule limit" do
        configure("emits" => "comment_created", "topic_name" => "Analysis")
        execution = execute
        row = execution.admissions.first!
        task = Task.create!(name: "Completed", agent: @agent, creative: @creative,
          topic_id: row.context.dig("topic", "id"), status: "running",
          workflow_execution_id: execution.id, trigger_event_name: "comment_created", trigger_event_payload: row.context)
        reply = @creative.comments.create!(topic_id: task.topic_id, user: @agent, task: task, content: "Result", skip_dispatch: true)
        task.task_actions.create!(action_type: "reply_created", status: "done", payload: { "comment_id" => reply.id })
        task.update!(status: "done")
        Settlement.new(execution).call
        child = execution.outboxes.find_by!(key: "child")
        Recovery.outbox(child)
        child.reload.deliver!(child.claim_token)
        child_execution = Execution.find_by!(input_event_id: child.context.dig("event", "id"))
        assert_equal execution.chain_id, child_execution.chain_id
        assert_equal "cycle", child_execution.reason
        assert_equal 1, execution.chain.reload.task_count
        assert_equal child_execution.id, Recovery.dispatch(child.context).workflow_execution_id
        assert_nil Continuation.chain_for(child.context.deep_merge("topic" => { "id" => @source_topic.id }))
        assert_nil Continuation.chain_for("workflow" => { "execution_id" => -1 })
      end

      private

      def configure(attributes)
        @rule.update!(data: @rule.data.deep_merge("workflow_rule" => attributes))
      end

      def new_event!
        @context["event"] = SystemEvents::Envelope.root("comment_created", source: "comment_callback").to_h
      end

      def execute
        outcome = SystemEvents::Dispatcher.dispatch_with_outcome("comment_created", @context, source: "comment_callback")
        Execution.find(outcome.workflow_execution_id)
      end

      def invocation(execution)
        Comment.find(execution.context.dig("invocation", "comment", "id"))
      end

      def assert_blocked
        new_event!
        assert_no_difference "Comment.count" do
          assert_equal "scope_changed", execute.reason
        end
      end
    end
  end
end
