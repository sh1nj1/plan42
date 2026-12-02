# frozen_string_literal: true

require "test_helper"

module Collavre
  class DecisionAgentSelectionTest < ActiveSupport::TestCase
    setup do
      @human = users(:one)
      @chat = users(:ai_bot)
      @judge = users(:two)
      @judge.update!(llm_vendor: "typesafe", llm_model: "jev-latest", searchable: true)
      @parent = Creative.create!(description: "Decision parent", user: @human)
      @child = Creative.create!(description: "Decision task", user: @human, parent: @parent)
      CreativeShare.create!(creative: @parent, user: @chat, permission: :write)
      @judge_share = CreativeShare.create!(creative: @parent, user: @judge, permission: :feedback)
    end

    test "chat job resolver skips judgment-only pins policies and shared agents" do
      topic = @child.topics.create!(name: "Summary", user: @human, primary_agent: @judge)
      resolver = Object.new.extend(AiAgentResolvable)
      policy = Struct.new(:arbitration_config).new({ "primary_agent_id" => @judge.id })
      shares = [ @judge_share, CreativeShare.find_by!(creative: @parent, user: @chat) ]
      Orchestration::PolicyResolver.stub(:new, policy) do
        @child.effective_origin.stub(:all_shared_users, shares) do
          assert_equal @chat, resolver.send(:resolve_ai_agent, @child, topic.id)
          topic.update!(primary_agent: nil)
          assert_equal @chat, resolver.send(:resolve_ai_agent, @child, topic.id)
          topic.update!(primary_agent: @chat)
          assert_equal @chat, resolver.send(:resolve_ai_agent, @child, topic.id)
          assert_equal @chat, resolver.send(:resolve_ai_agent, @child, nil)
        end
      end
    end

    test "summary jobs never replace an unavailable session agent" do
      topic = @child.topics.create!(name: "Private", user: @human,
        primary_agent: @chat, session_id: "private-session")
      [ CompressJob.new, MergeCommentsJob.new ].each do |job|
        assert_equal @chat, job.send(:resolve_ai_agent, @child, topic.id)
      end
      @chat.update!(llm_vendor: "typesafe")
      @judge.update!(llm_vendor: "google")
      [ @judge.id, nil ].each do |primary_id|
        policy = Struct.new(:arbitration_config).new({ "primary_agent_id" => primary_id })
        Orchestration::PolicyResolver.stub(:new, policy) do
          [ CompressJob.new, MergeCommentsJob.new ].each do |job|
            assert_nil job.send(:resolve_ai_agent, @child, topic.id)
          end
        end
      end
    end

    test "capability-only vendors are excluded from chat assignment surfaces" do
      capabilities = AiClient.vendor_capabilities.dup
      AiClient.stub(:vendor_capabilities, capabilities) do
        AiClient.register_vendor_capabilities("acme", capabilities: [ :judge ])
        @judge.update!(llm_vendor: "acme", creator: @human)
        assert_not_includes AiClient.vendor_options.map(&:last), "acme"
        assert_not @judge.supports?(:chat)
        assert_not @judge.supports?(:judge)
        assert_nil @child.find_ai_agent(:feedback, capability: :judge)
        assert_not_includes User.chat_capable, @judge
        assert_not_includes User.mentionable_for(@child), @judge
        assert_judge_unavailable_to_rules
        assert_includes User.chat_capable, @chat
      end
    end

    test "chat assignment scopes normalize stored vendor names" do
      [ "Typesafe", " typesafe " ].each do |vendor|
        @judge.update!(llm_vendor: vendor, creator: @human)
        assert_not @judge.supports?(:chat)
        assert_not_includes User.chat_capable, @judge
        assert_not_includes User.mentionable_for(@child), @judge
        assert_judge_unavailable_to_rules
      end
    end

    test "changing to a judgment-only vendor preserves session identity while releasing routing pins" do
      session = @parent.topics.create!(name: "Session", user: @human, primary_agent: @chat, session_id: "resume-session")
      pin = @parent.topics.create!(name: "Routing pin", user: @human, primary_agent: @chat)

      @chat.update!(llm_vendor: "typesafe")

      assert_nil pin.reload.primary_agent_id
      assert_equal @chat.id, session.reload.primary_agent_id
      assert_equal session, @parent.topics.find_by(primary_agent_id: @chat.id, session_id: "resume-session")
      assert_no_difference -> { @parent.topics.count } do
        resumed = AiAgent::SessionProvisioner.new(@human).find_or_create_topic(@parent, @chat, "resume-session", "Resume")
        assert_equal session, resumed
      end
    end

    test "changing to a judgment-only vendor releases ordinary primary pins" do
      topics = [ @parent, @child ].map do |creative|
        creative.topics.create!(name: "Pinned", user: @human, primary_agent: @chat)
      end
      other_topic = @parent.topics.create!(name: "Other", user: @human, primary_agent: @judge)
      @chat.update!(llm_vendor: "google")
      topics.each { |topic| assert_equal @chat.id, topic.reload.primary_agent_id }
      @chat.update!(llm_vendor: " Typesafe ")
      topics.each { |topic| assert_nil topic.reload.primary_agent_id }
      assert_equal @judge.id, other_topic.reload.primary_agent_id
    end

    test "released primary pin allows ambient routing to another chat agent" do
      other = users(:three)
      other.update!(llm_vendor: "google", routing_expression: 'event_name == "comment_created"')
      [ @chat, other ].each do |agent|
        agent.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
      end
      CreativeShare.create!(creative: @child, user: other, permission: :feedback)
      topic = @child.topics.create!(name: "Pinned", user: @human, primary_agent: @chat)
      context = { "event_name" => "comment_created", "creative" => { "id" => @child.id },
                  "topic" => { "id" => topic.id } }
      assert_equal [ @chat ], Orchestration::Matcher.new(context).match
      @chat.update!(llm_vendor: "typesafe")
      assert_includes Orchestration::Matcher.new(context).match, other
    end

    test "failed vendor updates preserve primary pins" do
      topic = @child.topics.create!(name: "Pinned", user: @human, primary_agent: @chat)
      assert_not @chat.update(llm_vendor: "typesafe", email: nil)
      assert_equal @chat.id, topic.reload.primary_agent_id
    end

    test "missing-agent translations require chat support and write permission" do
      en = I18n.t("collavre.drop_trigger.no_agent", locale: :en, parent_description: "Stage")
      ko = I18n.t("collavre.drop_trigger.no_agent", locale: :ko, parent_description: "Stage")
      assert_includes en, "chat-capable AI agent with write permission"
      assert_includes ko, "대화 가능한 AI 에이전트"
      assert_includes ko, "쓰기 권한"
    end

    test "loop evaluators omit topic session routing while retaining usage attribution" do
      task = Task.new(creative: @child, agent: @chat, topic_id: @child.main_topic.id)
      sessions = []
      [ TriggerLoopCheckJob.new, TriggerLoopVerifyJob.new ].each do |job|
        factory = lambda do |**options|
          context = options.fetch(:context).dup
          sessions << context.delete(:evaluation_session_id)
          assert_equal({ user: @chat, usage_source_task: task }, context)
          assert_equal "Evaluate only", options.fetch(:system_prompt)
          :evaluator
        end
        AiClient.stub(:new, factory) do
          2.times { assert_equal :evaluator, job.send(:decision_client, @chat, task, "Evaluate only") }
        end
      end
      assert sessions.all?(&:present?)
      assert_equal 4, sessions.uniq.size
    end

    test "native decisions are preferred and feedback permission includes write" do
      job = TriggerLoopCheckJob.new
      assert_equal @judge, job.send(:pick_fallback_agent, @parent, @child)
      assert_equal @chat, @child.find_ai_agent(:feedback, capability: :chat)
      assert_equal @judge, @child.find_ai_agent(:feedback, capability: :judge)
    end

    test "read-only and locally revoked native agents cannot judge" do
      @judge_share.update!(permission: :read)
      assert_equal @chat, TriggerLoopCheckJob.new.send(:pick_fallback_agent, @parent, @child)
      @judge_share.update!(permission: :write)
      CreativeShare.create!(creative: @child, user: @judge, permission: :no_access)
      assert_nil @child.find_ai_agent(:feedback, capability: :judge)
      assert_equal @chat, TriggerLoopCheckJob.new.send(:pick_fallback_agent, @parent, @child)
      assert_equal @chat, TriggerLoopVerifyJob.new.send(:pick_verifier_agent, @parent, @chat.id, @child)
    end

    test "keep continuation rejects a judgment-only task agent" do
      topic = @child.main_topic
      seed_loop!(@child, { "source" => "keep", "agent_id" => @judge.id }, topic: topic)
      assert_nil @child.trigger_loop_agent(topic: topic)
      assert @child.saved_loop_agent_unavailable?(topic: topic)
    end

    test "nearest native share wins across agents" do
      near_judge = users(:three)
      near_judge.update!(llm_vendor: "typesafe", llm_model: "jev-preview")
      CreativeShare.create!(creative: @child, user: near_judge, permission: :feedback)
      assert_equal near_judge, @child.find_ai_agent(:feedback, capability: :judge)
    end

    test "chat fallback verifier prefers a different authorized agent" do
      @judge_share.update!(permission: :read)
      other = users(:three)
      other.update!(llm_vendor: "google", llm_model: "test")
      share = CreativeShare.create!(creative: @parent, user: other, permission: :feedback)
      job = TriggerLoopVerifyJob.new
      assert_equal other, job.send(:pick_verifier_agent, @parent, @chat.id, @child)
      share.update!(permission: :read)
      assert_equal @chat, job.send(:pick_verifier_agent, @parent, @chat.id, @child)
    end

    test "native verifier prefers another native agent over self" do
      @chat.update!(llm_vendor: "openai", llm_model: "gpt-6-luna")
      assert_equal @judge, TriggerLoopVerifyJob.new.send(:pick_verifier_agent, @parent, @chat.id, @child)
      @judge_share.update!(permission: :read)
      assert_equal @chat, TriggerLoopVerifyJob.new.send(:pick_verifier_agent, @parent, @chat.id, @child)
    end

    test "OpenAI chat agents are not preferred as native verifiers" do
      @chat.update!(llm_vendor: "openai", llm_model: "gpt-4o")
      assert @chat.supports?(:chat)
      assert_not @chat.supports?(:judge)
      assert_equal @judge, TriggerLoopCheckJob.new.send(:pick_fallback_agent, @parent, @child)
      assert_equal @judge, TriggerLoopVerifyJob.new.send(:pick_verifier_agent, @parent, @judge.id, @child)

      @judge_share.update!(permission: :read)
      assert_nil @child.find_ai_agent(:feedback, capability: :judge)
      assert_equal @chat, TriggerLoopCheckJob.new.send(:pick_fallback_agent, @parent, @child)
      assert_equal @chat, TriggerLoopVerifyJob.new.send(:pick_verifier_agent, @parent, @judge.id, @child)
    end

    test "trigger execution ignores judgment-only agents with write permission" do
      @judge_share.update!(permission: :write)
      assert_equal @chat, @child.trigger_loop_agent(topic: @child.main_topic)
      assert_equal @chat, DropTriggerJob.new.send(:find_trigger_agent, @child)
    end

    test "queued judgment-only agent is rejected at execution" do
      task = Task.create!(name: "Chat task", agent: @judge, creative: @child, status: "pending")
      AiAgentJob.new.perform(task)
      assert_equal "cancelled", task.reload.status
    end

    test "judgment-only agents cannot be mentioned or routed for chat" do
      assert_not_includes User.mentionable_for(@child), @judge
      assert_includes User.mentionable_for(@child), @human
      context = { "creative" => { "id" => @child.id } }
      assert_not Orchestration::Matcher.permits_creative_access?(context, @judge)
      assert_equal :rejected, AiAgentJob.new.perform(@judge.id, "comment_created", context)
    end

    test "native incomplete reasons use an authorized chat agent without changing the verdict" do
      task = Task.new(creative: @child, agent: @chat)
      client = Object.new
      client.define_singleton_method(:chat) { |*| "PR still missing" }
      AiClient.stub(:new, client) do
        reason = TriggerLoopVerifyJob.new.send(:incomplete_reason, { "source" => "judge" }, "Task", task)
        assert_equal "PR still missing", reason
      end
    end

    test "native explanation failure keeps the incomplete verdict" do
      task = Task.new(creative: @child, agent: @chat)
      client = Object.new
      client.define_singleton_method(:chat) { |*| raise "Explanation unavailable" }
      AiClient.stub(:new, client) do
        assert_equal I18n.t("collavre.trigger_loop.incomplete_reason"),
          TriggerLoopVerifyJob.new.send(:incomplete_reason, { "source" => "judge" }, "Task", task)
      end
    end

    test "missing-agent notice requires a writable chat agent" do
      CreativeShare.where(creative: @parent, user: @chat).destroy_all
      @judge_share.update!(permission: :write)
      assert_difference -> { @parent.comments.count }, 1 do
        Creatives::DropTriggerMissingAgentNotifier.new(creative: @parent).call
      end
    end

    test "manual restart context selects chat rather than judgment-only agent" do
      @judge_share.update!(permission: :write)
      command = Creatives::TriggerActionCommand.new(creative: @child, user: @human, action: "resume")
      assert_equal @chat, command.send(:trigger_context).last
    end

    test "human reply resumes loop with a chat agent" do
      @parent.update!(data: { "trigger" => { "on_child_enter" => true } })
      @judge_share.update!(permission: :write)
      topic = @child.topics.create!(name: "Drop Trigger", user: @human)
      seed_loop!(@child, { "state" => "awaiting_user", "trigger_topic_id" => topic.id })
      reply = @child.comments.create!(content: "Continue", user: @human, topic: topic, skip_dispatch: true)
      SystemEvents::Dispatcher.stub(:dispatch, []) { reply.send(:resume_trigger_loop_if_awaiting) }
      assert_equal "running", loop_config(@child, topic: topic)["state"]
      assert_includes @child.comments.order(:id).last.content, "@#{@chat.name}:"
    end

    test "chat reason avoids a second call and missing chat reason is localized" do
      task = Task.new(creative: @child, agent: @chat)
      job = TriggerLoopVerifyJob.new
      AiClient.stub(:new, ->(*) { flunk "Must not request a second chat judgment" }) do
        assert_equal "Missing PR", job.send(:incomplete_reason, { "reason" => "Missing PR", "source" => "chat" }, "Task", task)
        assert_equal I18n.t("collavre.trigger_loop.incomplete_reason"),
          job.send(:incomplete_reason, { "source" => "chat" }, "Task", task)
      end
    end

    private

    # The rule editor only offers chat-capable agents; others are flagged unavailable.
    def assert_judge_unavailable_to_rules
      rule = Creative.new(description: "Rule", user: @human, parent: @parent, data: {
        "kind" => "workflow_rule",
        "workflow_rule" => { "on" => "comment_created", "handler" => { "type" => "agent", "agent_ids" => [ @judge.id ] } }
      })
      assert_equal [ I18n.t("collavre.workflow.editor.agent_unavailable") ],
                   Workflow::Editor.new(rule, @human).rule_json[:warnings]
    end
  end
end
