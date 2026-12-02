# frozen_string_literal: true

require "test_helper"
require_relative "../../../support/workflow_creative_helper"

module Collavre
  module Orchestration
    class WorkflowRoutingTest < ActiveSupport::TestCase
      include WorkflowCreativeHelper

      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        User.where.not(llm_vendor: nil).update_all(routing_expression: nil)
        @agent.reload.update!(routing_expression: "true", endpoint_health_status: :online,
                              endpoint_health_checked_at: Time.current)
        @workflow = create_rule_container
        @creative = create_workflow_creative(description: "Routing", data: { "context_ids" => [ @workflow.id ] })
        grant_feedback(@agent)
        @other = User.create!(email: "workflow-agent@example.com", name: "Workflow agent", password: "password",
                              llm_vendor: "openai", endpoint_health_status: :online,
                              endpoint_health_checked_at: Time.current)
        grant_feedback(@other)
        @context = { "creative" => { "id" => @creative.id }, "event_name" => "comment_created", "chat" => {} }
      end

      test "no pinned workflow falls back to agent routing" do
        @creative.update!(data: {})
        assert_equal [ @agent ], match
      end

      [ [], [ { "context_ids" => [ 1 ] } ], "legacy", 42, 1.5, true, false, nil ].each do |metadata|
        test "falls back for non-object target metadata #{metadata.inspect}" do
          Creative.where(id: @creative.id).update_all([ "data = ?", metadata.to_json ])

          assert_equal [ @agent ], match
        end

        test "preserves pins through non-object ancestor metadata #{metadata.inspect}" do
          grandparent = create_workflow_creative(description: "Grandparent",
            data: { "context_ids" => [ @workflow.id ] })
          parent = create_workflow_creative(description: "Parent", parent: grandparent)
          @creative.update!(parent: parent, data: {})
          Creative.where(id: parent.id).update_all([ "data = ?", metadata.to_json ])
          agent_rule

          assert_equal [ @other ], match
        end
      end

      test "an unconditional rule chooses its agent exclusively" do
        agent_rule
        assert_equal [ @other ], match
      end

      test "matched rules always route without any matching policy" do
        assert_empty OrchestratorPolicy.where(policy_type: "matching")
        rule = agent_rule
        matcher = Matcher.new(@context)
        assert_equal [ @other ], matcher.match
        assert_equal rule.id, matcher.workflow_rule.creative_id
      end

      test "legacy workflow routing policies no longer disable rules" do
        %w[off shadow].each do |legacy|
          OrchestratorPolicy.create!(policy_type: "matching", config: { "workflow_routing" => legacy })
        end
        agent_rule
        assert_equal [ @other ], match
      end

      test "auto rule selects agents by ordinary expression routing and keeps the workflow" do
        rule = auto_rule
        matcher = Matcher.new(@context)
        assert_equal [ @agent ], matcher.match
        assert_equal rule.id, matcher.workflow_rule.creative_id
        assert matcher.workflow_rule.auto?
        assert_equal rule.data["workflow_rule"].merge("instruction" => rule.description), matcher.workflow_snapshot
      end

      test "auto rule selects the topic primary agent" do
        @other.update!(routing_expression: "true")
        pin_primary
        rule = auto_rule
        matcher = Matcher.new(@context)
        assert_equal [ @agent ], matcher.match
        assert_equal rule.id, matcher.workflow_rule.creative_id
      end

      test "auto rule with no routable agent is an exclusive empty decision that keeps the rule" do
        @agent.update!(routing_expression: nil)
        rule = auto_rule
        matcher = Matcher.new(@context)
        warnings = []
        Rails.logger.stub(:warn, ->(line) { warnings << line }) { assert_empty matcher.match }
        assert_equal rule.id, matcher.workflow_rule.creative_id
        assert warnings.any? { |line| line.include?("workflow_no_eligible_responder rule_id=#{rule.id}") }
      end

      test "auto rule ignores agents named by later rules" do
        auto_rule(sequence: 1)
        agent_rule(sequence: 2)
        assert_equal [ @agent ], match
      end

      test "a shared workflow pin chooses the origin rule agent instead of the expression agent" do
        agent_rule
        linked = @workflow.create_linked_creative_for_user(users(:two))
        @creative.update!(data: { "context_ids" => [ linked.id ] })

        assert_equal [ @other ], match
      end

      test "first matching rule wins" do
        agent_rule(sequence: 1)
        agent_rule(agent: @agent, sequence: 2)
        assert_equal [ @other ], match
      end

      test "a condition miss continues to the next rule" do
        rule = agent_rule(agent: @agent, sequence: 1)
        rule.data["workflow_rule"]["when"] = { "body_contains" => [ "missing" ] }
        rule.save!
        agent_rule(sequence: 2)
        assert_equal [ @other ], match
      end

      [ false, true ].each do |missing_author|
        test "looks up #{missing_author ? 'missing' : 'present'} author once across all workflow rules" do
                    author = missing_author ? nil : @user
          @context["comment"] = { "user_id" => author&.id, "content" => "Ready" }
          original_context = @context.deep_dup
          rules = Array.new(Workflow::Resolver::MAX_RULES) do |index|
            routing_rule(index, { "author_agent" => false, "body_contains" => [ "absent" ] })
          end
          rules[-1] = routing_rule(rules.size, { "author_agent" => false })
          calls = []
          finder = ->(attributes) { calls << attributes; author }
          matcher = Matcher.new(@context)

          matcher.stub(:workflow_rules, rules) do
            User.stub(:find_by, finder) do
              expected = author ? @other : @agent
              assert_equal [ expected ], matcher.match
            end
          end

          assert_equal 1, calls.size
          assert_equal({ id: author&.id }, calls.first)
          assert_equal original_context, @context
        end
      end

      test "skips author lookups without author predicates or after source and event mismatches" do
                @context["comment"] = { "user_id" => @user.id }
        @context[SystemEvents::Envelope::KEY] = SystemEvents::Envelope.root(
          "comment_created", source: "comment_callback"
        ).to_h
        conditions = [
          { "body_contains" => [ "absent" ] },
          { "source" => [ "cron" ], "author_agent" => false },
          { "author_agent" => false }
        ]
        rules = conditions.each_with_index.map { |condition, index| routing_rule(index, condition) }
        rules[-1] = rules.last.with(event_name: "other_event")
        matcher = Matcher.new(@context)

        matcher.stub(:workflow_rules, rules) do
          User.stub(:find_by, ->(*) { flunk "author must not be queried" }) do
            assert_equal [ @agent ], matcher.match
          end
        end
      end

      test "looks up authors independently for separate events" do
                rules = [ routing_rule(1, { "author_agent" => false }) ]
        calls = []
        finder = lambda do |attributes|
          calls << attributes
          [ @user, @agent ].find { |author| author.id == attributes[:id] }
        end

        User.stub(:find_by, finder) do
          [ @user, @agent ].each do |author|
            context = @context.merge("comment" => { "user_id" => author.id })
            matcher = Matcher.new(context)
            matcher.stub(:workflow_rules, rules) do
              expected = author == @user ? @other : @agent
              assert_equal [ expected ], matcher.match
            end
          end
        end

        assert_equal [ { id: @user.id }, { id: @agent.id } ], calls
      end

      test "Liquid failures identify the rule without exposing its condition" do
        failing_rules = 2.times.map do |index|
          rule = agent_rule(sequence: index)
          rule.data["workflow_rule"]["when"] = { "liquid" => "{% confidential_customer_tag %}" }
          rule.save!
          rule
        end
        agent_rule(sequence: 3)

        lines = []
        Rails.logger.stub(:error, ->(line) { lines << line }) do
          assert_equal [ @other ], match
        end
        assert_equal failing_rules.map { |rule|
          "[Workflow::Conditions] Liquid error=Liquid::SyntaxError rule_id=#{rule.id}"
        }, lines
      end

      %w[none human].each do |type|
        test "matched #{type} blocks expression evaluation" do
          create_workflow_rule(parent: @workflow, handler: { "type" => type })
          assert_exclusive_empty
        end
      end

      test "unauthorized agents block fallback and warn" do
        agent_rule
        CreativeSharesCache.where(creative: @creative, user: @other).delete_all
        CreativeShare.where(creative: @creative, user: @other).delete_all
        warnings = []
        Rails.logger.stub(:warn, ->(line) { warnings << line }) { assert_exclusive_empty }
        assert warnings.any? { |line| line.include?("no_eligible_responder") }
      end

      test "workflow agents obey inbox confinement" do
        @creative.update!(data: @creative.data.merge("kind" => "inbox"))
        @other.update!(llm_vendor: "anthropic", llm_model: "claude-code")
        AgentSubscription.create!(agent: @other, token: SecureRandom.hex(8))
        agent_rule
        assert_exclusive_empty
      end

      # Context bar order: contexts inherited from ancestors come first.
      test "inherited context rules precede own context rules" do
        inherited = create_rule_container
        parent = create_workflow_creative(description: "Parent", data: { "context_ids" => [ inherited.id ] })
        @creative.update!(parent: parent)
        create_workflow_rule(parent: inherited, handler: { "type" => "none" })
        agent_rule
        assert_equal [], match
      end

      test "disabled workflow pins fall back" do
        agent_rule
        @creative.update!(data: @creative.data.merge("disabled_context_ids" => [ @workflow.id ]))
        assert_equal [ @agent ], match
      end

      test "event mismatch falls back" do
        agent_rule
        @context["event_name"] = "other_event"
        assert_equal [ @agent ], match
      end

      test "invalid rule JSON is skipped before a valid rule" do
        create_workflow_rule(parent: @workflow, sequence: 1).update!(data: {
          "kind" => "workflow_rule", "workflow_rule" => "bad JSON structure"
        })
        agent_rule(sequence: 2)
        assert_equal [ @other ], match
      end

      test "mention wins before workflow resolution" do
        agent_rule
        @context["chat"] = { "mentioned_user" => { "id" => @agent.id } }
        Workflow::Resolver.stub(:new, ->(*) { flunk "mention must win" }) { assert_equal [ @agent ], match }
      end

      test "preserves the session identity before resolving workflows" do
        pin_session
        agent_rule
        matcher = Matcher.new(@context)
        Workflow::Resolver.stub(:new, ->(*) { flunk "session topics must not resolve workflows" }) do
          assert_equal [ @agent ], matcher.match
        end
        assert_nil matcher.workflow_rule
        assert_nil matcher.workflow_snapshot
      end

      test "ineligible session identity blocks workflow and expression fallback" do
        pin_session
        agent_rule
        @other.update!(routing_expression: "true")
        CreativeSharesCache.where(creative: @creative, user: @agent).delete_all
        CreativeShare.where(creative: @creative, user: @agent).delete_all
        assert_empty match
      end

      test "explicit mention still precedes session identity and workflow" do
        pin_session
        agent_rule
        @context["chat"] = { "mentioned_user" => { "id" => @other.id } }
        assert_equal [ @other ], match
      end

      test "an offline workflow responder does not fall back to an online primary" do
        agent_rule
        pin_primary
        @other.update!(endpoint_health_status: :offline)

        assert_empty match
      end

      test "matched workflow precedes the topic primary agent and retains its snapshot" do
        rule = agent_rule
        pin_primary
        matcher = Matcher.new(@context)
        assert_equal [ @other ], matcher.match
        assert_equal rule.id, matcher.workflow_rule.creative_id
        assert_equal rule.data["workflow_rule"].merge("instruction" => rule.description), matcher.workflow_snapshot
      end

      %w[none human].each do |handler|
        test "matched #{handler} blocks the topic primary agent" do
          pin_primary
          create_workflow_rule(parent: @workflow, handler: { "type" => handler })
          assert_exclusive_empty
        end
      end

      test "ineligible workflow responder blocks the topic primary agent" do
        pin_primary
        agent_rule(agent: @user)
        assert_exclusive_empty
      end

      test "workflow miss falls back to primary even without a routing expression" do
        pin_primary
        @agent.update!(routing_expression: nil)
        agent_rule
        @context["event_name"] = "other_event"
        assert_equal [ @agent ], match
      end

      test "condition miss falls back to primary and ineligible primary blocks expressions" do
        pin_primary
        rule = agent_rule
        rule.data["workflow_rule"]["when"] = { "body_contains" => [ "absent" ] }
        rule.save!
        assert_equal [ @agent ], match
        CreativeSharesCache.where(creative: @creative, user: @agent).delete_all
        CreativeShare.where(creative: @creative, user: @agent).delete_all
        @other.update!(routing_expression: "true")
        assert_empty match
      end

      test "workflow dispatch remains permitted by assignment revalidation entry points" do
        agent_rule
        topic = @creative.topics.create!(name: "Unassigned", user: @user)
        @context["topic"] = { "id" => topic.id }
        matcher = Matcher.new(@context)
        assert_equal [ @other ], matcher.match
        assert matcher.assignment_permits?(@other)
        assert Matcher.permits_assignment?(@context, @other)
        assert_equal @context, Matcher.prepare_waiting_payload(@context, @other)
      end

      test "archived workflow and rule creatives do not route" do
        rule = agent_rule
        rule.update!(archived_at: Time.current)
        assert_equal [ @agent ], match
        rule.update!(archived_at: nil)
        @workflow.update!(archived_at: Time.current)
        assert_equal [ @agent ], match
      end

      test "rules above MAX_RULES cannot route and warn" do
        Workflow::Resolver::MAX_RULES.times do |index|
          rule = agent_rule(sequence: index)
          rule.data["workflow_rule"]["when"] = { "body_contains" => [ "absent" ] }
          rule.save!
        end
        agent_rule(sequence: Workflow::Resolver::MAX_RULES)
        warnings = []
        Rails.logger.stub(:warn, ->(line) { warnings << line }) { assert_equal [ @agent ], match }
        assert warnings.any? { |line| line.include?("Discarded 1 valid rules") }
      end

      test "review author wins over mention primary and workflow" do
        agent_rule
        topic = @creative.topics.create!(name: "Review", user: @user)
        topic.set_primary_agent!(@other)
        quote = @creative.comments.create!(user: @agent, topic: topic, content: "Draft")
        review = @creative.comments.create!(user: @user, topic: topic, content: "Revise", quoted_comment: quote)
        @context.merge!("topic" => { "id" => topic.id }, "comment" => { "id" => review.id },
                        "chat" => { "mentioned_user" => { "id" => @other.id } })
        Workflow::Resolver.stub(:new, ->(*) { flunk "review must win" }) { assert_equal [ @agent ], match }
      end

      test "propagates unexpected workflow errors" do
        Workflow::Resolver.stub(:new, ->(*) { raise "resolver failed" }) do
          assert_raises(RuntimeError) { match }
        end
      end

      test "deleted and human agent IDs are exclusive ineligible decisions" do
        rule = create_workflow_rule(parent: @workflow, handler: { "type" => "agent", "agent_ids" => [ @other.id ] })
        @other.destroy!
        assert_exclusive_empty
        rule.data["workflow_rule"]["handler"]["agent_ids"] = [ @user.id ]
        rule.save!
        assert_exclusive_empty
      end

      test "authorized workflow agents are returned in ID order" do
        create_workflow_rule(parent: @workflow, handler: {
          "type" => "agent", "agent_ids" => [ @other.id, @agent.id, @user.id, @other.id ]
        })
        assert_equal [ @agent, @other ].sort_by(&:id), match
      end

      test "workflow misses retain live channel and expression participation behavior" do
        @other.update!(llm_vendor: "anthropic", llm_model: "claude-code")
        subscription = AgentSubscription.create!(agent: @other, token: SecureRandom.hex(8))
        assert_equal [ @agent, @other ].sort_by(&:id), match
        @other.update!(routing_expression: "false")
        assert_equal [ @agent ], match
        @other.update!(routing_expression: "true")
        subscription.destroy!
        assert_equal [ @agent ], match
      end

      private

      def pin_session
        @creative.update!(data: @creative.data.merge("kind" => "inbox"))
        @agent.update!(llm_vendor: "anthropic", llm_model: "claude-code", routing_expression: nil)
        topic = AiAgent::SessionProvisioner.new(@user).find_or_create_topic(
          @creative, @agent, "workflow-priority-session", "Workflow priority"
        )
        AgentSubscription.create!(agent: @agent, session_id: topic.session_id, token: SecureRandom.hex(8))
        @context["topic"] = { "id" => topic.id }
      end

      def pin_primary
        topic = @creative.topics.create!(name: "Assigned", user: @user)
        topic.set_primary_agent!(@agent)
        @context["topic"] = { "id" => topic.id }
      end

      def routing_rule(id, conditions)
        Workflow::Rule.new(creative_id: id, event_name: "comment_created", conditions: conditions,
                           handler_type: "agent", agent_ids: [ @other.id ], emits: nil)
      end

      def grant_feedback(agent)
        CreativeShare.create!(creative: @creative, user: agent, permission: "feedback")
        CreativeSharesCache.find_or_create_by!(creative: @creative, user: agent, permission: :feedback)
      end

      def agent_rule(agent: @other, **attributes)
        create_workflow_rule(parent: @workflow, handler: { "type" => "agent", "agent_ids" => [ agent.id ] }, **attributes)
      end

      def auto_rule(**attributes)
        create_workflow_rule(parent: @workflow, handler: { "type" => "agent", "agent_ids" => [] }, **attributes)
      end

      def match
        Matcher.new(@context).match
      end

      def assert_exclusive_empty
        matcher = Matcher.new(@context)
        matcher.stub(:match_by_expression, -> { flunk "matched workflow must not evaluate expressions" }) do
          assert_empty matcher.match
        end
      end
    end
  end
end
