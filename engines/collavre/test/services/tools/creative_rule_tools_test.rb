# frozen_string_literal: true

require "test_helper"
require_relative "../../support/workflow_creative_helper"

module Collavre
  module Tools
    # creative_type / rule inputs on creative_create_service and creative_update_service.
    class CreativeRuleToolsTest < ActiveSupport::TestCase
      include ActiveJob::TestHelper
      include WorkflowCreativeHelper

      setup do
        @user = users(:one)
        Current.user = @user
        @original_adapter = ActiveJob::Base.queue_adapter
        ActiveJob::Base.queue_adapter = :test
        @container = create_rule_container(description: "Automation")
        @payload = { "on" => "child_added", "handler" => { "type" => "agent", "agent_ids" => [] } }
      end

      teardown do
        Current.user = nil
        ActiveJob::Base.queue_adapter = @original_adapter
      end

      test "creates a workflow rule with settings in one call" do
        result = create(creative_type: "workflow_rule", rule: {
          on: "comment_created", handler: { type: "human" }, when: { body_contains: [ "deploy" ] },
          run: { mode: "until_done", max: 5, cooldown: 30 }
        })

        assert result[:success], result.inspect
        rule = Creative.find(result[:id])
        assert rule.workflow_rule?
        assert_equal @container.id, rule.parent_id
        expected = {
          "on" => "comment_created", "handler" => { "type" => "human" }, "when" => { "body_contains" => [ "deploy" ] },
          "run" => { "mode" => "until_done", "max" => 5, "cooldown" => 30 }
        }
        assert_equal expected, rule.data["workflow_rule"]
        assert_equal "Rule body", rule.data["markdown_source"]
        assert_equal "workflow_rule", result[:creative_type]
        assert result[:rule_valid]
        assert_equal [], result[:rule_errors]
        assert_equal expected, result[:rule]
        assert_equal "comment_created", Workflow::Rule.from(rule).event_name
      end

      test "a workflow rule's long description is never split into children" do
        long = "Rule title\n#{(1..6).map { |i| "step #{i}" }.join("\n")}"

        created = CreativeCreateService.new.call(description: long, parent_id: @container.id, creative_type: "workflow_rule")
        assert created[:success], created.inspect
        assert_nil created[:split]
        rule = Creative.find(created[:id])
        assert_empty rule.children

        updated = CreativeUpdateService.new.call(id: rule.id, description: "#{long}\nstep 7")
        assert updated[:success], updated.inspect
        assert_nil updated[:split]
        assert_empty rule.reload.children

        with_settings = CreativeCreateService.new.call(
          description: long, parent_id: @container.id, creative_type: "workflow_rule", rule: @payload
        )
        assert with_settings[:success], with_settings.inspect
        assert_nil with_settings[:split]
      end

      test "creates a rule without settings in the template state" do
        result = create(creative_type: "workflow_rule")

        assert result[:success], result.inspect
        assert Creative.find(result[:id]).workflow_rule?
        assert_not result[:rule_valid]
      end

      test "creates a free-form typed creative and plain creatives report an empty type" do
        typed = create(creative_type: "Project")
        plain = create

        assert_equal "project", Creative.find(typed[:id]).creative_type
        assert_equal "project", typed[:creative_type]
        assert_equal "", plain[:creative_type]
        assert_not plain.key?(:rule)
      end

      test "an invalid rule creates nothing and returns the parser errors" do
        assert_no_difference -> { Creative.count } do
          result = create(creative_type: "workflow_rule", rule: { on: "nope", handler: { type: "agent" } })

          assert_equal "Invalid rule", result[:error]
          assert_includes result[:details], Workflow::Rule.error(:unknown_event, event: "nope")
        end
      end

      test "invalid Liquid conditions are rejected like the rule editor" do
        assert_no_difference -> { Creative.count } do
          result = create(creative_type: "workflow_rule", rule: @payload.merge("when" => { "liquid" => "{% if %}" }))

          assert_equal [ Workflow::Rule.error(:invalid_liquid) ], result[:details]
        end
      end

      test "a rule without the workflow_rule type creates nothing" do
        assert_no_difference -> { Creative.count } do
          result = create(rule: @payload)

          assert_match(/requires a workflow_rule Creative/, result[:error])
        end
      end

      test "type transitions reject protected and misplaced types" do
        assert_no_difference -> { Creative.count } do
          inbox = create(creative_type: "inbox")
          root = CreativeCreateService.new.call(description: "Root rule", creative_type: "workflow_rule")

          assert_equal "Failed to create Creative", inbox[:error]
          assert_includes inbox[:details], I18n.t("collavre.creatives.types.errors.protected")
          assert_includes root[:details], I18n.t("collavre.creatives.types.errors.incompatible")
        end
      end

      test "a writer without admin on the parent cannot create a rule" do
        writer = share(@container, users(:two), :write)

        assert_no_difference -> { Creative.count } do
          result = Current.set(user: writer) { create(creative_type: "workflow_rule", rule: @payload) }

          assert_includes result[:details], I18n.t("collavre.creatives.types.errors.admin_required")
        end
      end

      test "agents cannot create rules where review applies" do
        @container.update!(data: @container.data.merge("ai_write_policy" => "review"))
        task, agent = agent_turn(@container)

        assert_no_difference -> { Creative.count } do
          result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
            create(creative_type: "workflow_rule", rule: @payload)
          end

          assert_match(/ai_write_policy=review/, result[:error])
          assert_equal @container.id, result[:id]
        end
      end

      test "updates an existing rule's settings and keeps other metadata" do
        rule = create_workflow_rule(parent: @container)
        rule.update!(data: rule.data.merge("context_ids" => [ 7 ]))

        result = CreativeUpdateService.new.call(id: rule.id, rule: @payload)

        assert result[:success], result.inspect
        rule.reload
        assert_equal @payload, rule.data["workflow_rule"]
        assert_equal [ 7 ], rule.data["context_ids"]
        assert_equal "workflow_rule", result[:creative_type]
        assert result[:rule_valid]
      end

      test "converts a leaf into a rule with settings in one update" do
        leaf = create_workflow_creative(description: "Leaf", parent: @container)

        result = CreativeUpdateService.new.call(id: leaf.id, creative_type: "workflow_rule", rule: @payload)

        assert result[:success], result.inspect
        assert leaf.reload.workflow_rule?
        assert_equal @payload, leaf.data["workflow_rule"]
      end

      test "updates a free-form type" do
        leaf = create_workflow_creative(description: "Leaf", parent: @container)

        result = CreativeUpdateService.new.call(id: leaf.id, creative_type: "plan")

        assert result[:success], result.inspect
        assert_equal "plan", leaf.reload.creative_type
      end

      test "an invalid rule update rolls back every change" do
        rule = create_workflow_rule(parent: @container, description: "Before")

        result = CreativeUpdateService.new.call(id: rule.id, description: "After", rule: { "on" => "comment_created" })

        assert_equal "Invalid rule", result[:error]
        rule.reload
        assert_equal({ "on" => "comment_created", "handler" => { "type" => "human" } }, rule.data["workflow_rule"])
        assert_includes rule.description, "Before"
      end

      test "rule settings on a non-rule are rejected without other changes" do
        root = create_workflow_creative(description: "Root")

        result = CreativeUpdateService.new.call(id: root.id, description: "Changed", rule: @payload)

        assert_match(/requires a workflow_rule Creative/, result[:error])
        assert_not root.reload.data&.key?("workflow_rule")
        assert_includes root.description, "Root"
      end

      test "archived rules cannot be edited" do
        rule = create_workflow_rule(parent: @container, archived_at: Time.current)

        result = CreativeUpdateService.new.call(id: rule.id, rule: @payload)

        assert_match(/cannot be edited/, result[:error])
      end

      test "a rule writer without admin cannot change its settings" do
        rule = create_workflow_rule(parent: @container)
        writer = share(@container, users(:two), :write)

        result = Current.set(user: writer) { CreativeUpdateService.new.call(id: rule.id, rule: @payload) }

        assert_equal "No admin permission on the rule and its parent Creative", result[:error]
        assert_equal "human", rule.reload.data.dig("workflow_rule", "handler", "type")
      end

      test "rule errors follow the current locale" do
        root = create_workflow_creative(description: "Root")

        I18n.with_locale(:ko) do
          not_rule = CreativeUpdateService.new.call(id: root.id, rule: @payload)
          assert_equal I18n.t("collavre.tools.creative_type_fields.errors.rule_type_required", type: "workflow_rule"),
                       not_rule[:error]
          assert_match(/workflow_rule 크리에이티브/, not_rule[:error])

          archived = create_workflow_rule(parent: @container, archived_at: Time.current)
          result = CreativeUpdateService.new.call(id: archived.id, rule: @payload)
          assert_equal "이 규칙은 편집할 수 없습니다. 활성 상태이고 일반 문서 바로 아래에 있어야 합니다.", result[:error]
        end
      end

      test "a rule cannot be turned back into another type" do
        rule = create_workflow_rule(parent: @container)

        result = CreativeUpdateService.new.call(id: rule.id, creative_type: "")

        assert_equal "Failed to update Creative", result[:error]
        assert_includes result[:details], I18n.t("collavre.creatives.types.errors.protected")
        assert rule.reload.workflow_rule?
      end

      test "agents cannot change types or rules where review applies" do
        rule = create_workflow_rule(parent: @container)
        rule.update!(data: rule.data.merge("ai_write_policy" => "review"))
        task, agent = agent_turn(@container)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeUpdateService.new.call(id: rule.id, rule: @payload)
        end

        assert_match(/ai_write_policy=review/, result[:error])
        assert_equal "human", rule.reload.data.dig("workflow_rule", "handler", "type")
      end

      test "a shared admin can create a rule under another user's document" do
        admin = share(@container, users(:two), :admin)

        result = Current.set(user: admin) { create(creative_type: "workflow_rule", rule: @payload) }

        assert result[:success], result.inspect
        rule = Creative.find(result[:id])
        assert_equal @user, rule.user
        assert_equal @payload, rule.data["workflow_rule"]
      end

      test "approval replay judges rule admin from current shares, not a stale cache" do
        rule = create_workflow_rule(parent: @container)
        downgraded = share(@container, users(:two), :admin)
        # Revoked to write, but the permission cache still holds admin.
        CreativeShare.find_by!(creative: @container, user: downgraded)
                     .update_columns(permission: CreativeShare.permissions[:write])
        assert Workflow::RuleSettings.new(rule, downgraded).manageable?, "The stale cache still grants admin"

        result = Current.set(user: downgraded, authoritative_permissions: true) do
          CreativeUpdateService.new.call(id: rule.id, rule: @payload)
        end

        assert_equal "No admin permission on the rule and its parent Creative", result[:error]
        assert_equal "human", rule.reload.data.dig("workflow_rule", "handler", "type")
      end

      test "agents cannot convert a leaf into a rule when an ancestor's progress is under review" do
        @container.update!(data: @container.data.merge("ai_write_policy" => "review"))
        leaf = create_workflow_creative(description: "Leaf", parent: @container)
        leaf.update!(data: (leaf.data || {}).merge("ai_write_policy" => "auto"))
        task, agent = agent_turn(@container)

        # TypeTransition accepts any case/whitespace/NFKC spelling, so must the review check.
        [ "workflow_rule", "Workflow_Rule", " workflow_rule ", "ＷＯＲＫＦＬＯＷ_ＲＵＬＥ" ].each do |spelling|
          result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
            CreativeUpdateService.new.call(id: leaf.id, creative_type: spelling)
          end

          assert_match(/ai_write_policy=review/, result[:error], spelling.inspect)
          assert_not leaf.reload.workflow_rule?, spelling.inspect
        end
      end

      test "the rule editor endpoint still validates through the shared settings" do
        rule = create_workflow_rule(parent: @container)
        settings = Workflow::RuleSettings.new(rule, @user)

        assert settings.editable?
        assert settings.manageable?
        assert_equal [], settings.assign(on: "comment_created", handler: { type: "none" })
        assert_equal({ "on" => "comment_created", "handler" => { "type" => "none" } }, rule.data["workflow_rule"])
        assert_not_empty settings.assign("not a hash")
      end

      private

      def create(**options)
        CreativeCreateService.new.call(description: "Rule body", parent_id: @container.id, **options)
      end

      def share(creative, user, permission)
        perform_enqueued_jobs(only: PermissionCacheJob) do
          CreativeShare.create!(creative: creative, user: user, shared_by: @user, permission: permission)
        end
        user
      end

      def agent_turn(creative)
        agent = share(creative, users(:ai_bot), :write)
        topic = Topic.create!(creative: creative, user: @user, name: "Rule tools")
        task = Task.create!(agent: agent, creative: creative, topic_id: topic.id, name: "Rules", status: "running")
        [ task, agent ]
      end
    end
  end
end
