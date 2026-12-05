# frozen_string_literal: true

require "test_helper"
require_relative "../support/workflow_creative_helper"

# Rules live under ordinary documents; the only authoring endpoint updates a
# rule's settings.
class CreativesControllerWorkflowTest < ActionDispatch::IntegrationTest
  include WorkflowCreativeHelper

  setup do
    @original_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @user = users(:one)
    sign_in_as @user, password: "password"
    @workflow = create_rule_container
    @rule = create_workflow_rule(parent: @workflow, sequence: 2)
    @payload = { "on" => "comment_created", "handler" => { "type" => "none" } }
  end

  teardown do
    ActiveJob::Base.queue_adapter = @original_adapter
  end

  test "the workflow panel endpoints are gone" do
    assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path(workflow_path(@workflow)) }
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path(rule_path(@workflow), method: :post)
    end
  end

  test "edit page renders the inline editor notice for a rule container" do
    get "/creatives/#{@workflow.id}/edit"

    assert_response :success
    assert_select "h1", I18n.t("collavre.creatives.edit_title")
    assert_select ".workflow-editor", count: 0
  end

  test "edit page still requires write permission" do
    share(@workflow, users(:two), :read)
    sign_in_as users(:two), password: "password"

    get "/creatives/#{@workflow.id}/edit"

    assert_redirected_to "/creatives/#{@workflow.id}"
  end

  test "the inline editor renders the rule settings panel" do
    get "/creatives"

    assert_response :success
    assert_select "#inline-edit-form [data-workflow-rule-panel][hidden]" do |panel|
      assert_equal "/creatives/RULE_ID/workflow_rule", panel.first["data-url-template"]
      assert_equal I18n.t("collavre.workflow.editor.panel.auto"), JSON.parse(panel.first["data-labels"]).fetch("auto")
    end
    assert_select "[data-workflow-rule-panel] [data-template]", count: 6
    %w[pr_monitor secret_guard turn_context].each do |key|
      assert_select "[data-workflow-rule-panel] [data-template=#{key}]", count: 1
    end
    assert_select "[data-workflow-rule-panel] [data-field='handler.action'] option", count: 3
    assert_select "[data-workflow-rule-panel] [data-field='handler.reason'][maxlength='500']", count: 1
    assert_select "[data-workflow-rule-panel] [data-field='handler.content'][maxlength='4000']", count: 1
    assert_select "[data-workflow-rule-panel] [name]", count: 0
  end

  test "rule settings load with events, selectable agents and manage permission" do
    visible = users(:ai_bot)
    visible.update!(created_by_id: @user.id)
    users(:three).update!(llm_vendor: "google", searchable: false, name: "Private agent secret")
    @rule.update!(data: @rule.data.merge("workflow_rule" => { "on" => "child_added", "handler" => { "type" => "agent", "agent_ids" => [] } }))

    get rule_path(@rule), as: :json

    assert_response :success
    body = response.parsed_body
    assert_equal @rule.id, body.fetch("id")
    assert_equal "child_added", body.dig("rule", "on")
    assert_equal true, body.fetch("valid")
    assert_equal true, body.fetch("can_manage")
    assert_equal Collavre::SystemEvents::Vocabulary.names, body.fetch("events").map { |event| event.fetch("name") }
    assert_equal [ "child_added" ], body.fetch("events").find { |event| event["name"] == "child_added" }.fetch("sources")
    assert_equal %w[post_response pre_dispatch], body.fetch("events").select { |event| event["hook"] }.map { |event| event["name"] }
    assert_includes body.fetch("agents"), { "id" => visible.id, "name" => visible.name }
    assert_not_includes response.body, "Private agent secret"
  end

  test "a new rule without settings loads as invalid so the panel offers templates" do
    rule = create_workflow_creative(description: "Fresh", parent: @workflow, data: { "kind" => "workflow_rule" })

    get rule_path(rule), as: :json

    assert_response :success
    assert_nil response.parsed_body.fetch("rule")
    assert_equal false, response.parsed_body.fetch("valid")
  end

  test "a link row loads the rule it points to" do
    linked = create_workflow_creative(description: "Rule link", parent: @workflow, origin: @rule)

    get rule_path(linked), as: :json

    assert_response :success
    assert_equal @rule.id, response.parsed_body.fetch("id")
  end

  test "rule settings need read access and a rule" do
    plain = create_workflow_creative(description: "Plain", parent: @workflow)
    get rule_path(plain), as: :json
    assert_response :unprocessable_entity
    assert_equal I18n.t("collavre.workflow.editor.errors.not_direct_rule"), response.parsed_body.fetch("error")

    sign_in_as users(:two), password: "password"
    get rule_path(@rule), as: :json
    assert_response :forbidden
  end

  test "readers see rule settings without manage permission" do
    reader = users(:two)
    share(@workflow, reader, :write)
    sign_in_as reader, password: "password"

    get rule_path(@rule), as: :json

    assert_response :success
    assert_equal false, response.parsed_body.fetch("can_manage")
  end

  test "rules under any ordinary document can be updated, including nested documents" do
    folder = create_workflow_creative(description: "Plain folder", parent: @workflow, data: { "kind" => "project" })
    nested = create_workflow_rule(parent: folder)

    patch rule_path(nested), params: { workflow_rule: @payload }, as: :json

    assert_response :success
    assert_equal @payload, nested.reload.data.fetch("workflow_rule")
    assert_equal true, response.parsed_body.fetch("can_manage")
    assert_equal true, response.parsed_body.fetch("valid")
  end

  test "overlong execution topics are rejected atomically in both locales" do
    original = @rule.attributes.slice("description", "data")
    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      payload = @payload.merge("topic_name" => "한" * 256)
      patch rule_path(@rule), params: { description: "Do not persist", workflow_rule: payload }, as: :json
      assert_response :unprocessable_entity
      assert_includes response.body, I18n.t("collavre.workflow.rule.errors.topic_name_too_long", locale: locale, count: 255)
      assert_equal original, @rule.reload.attributes.slice("description", "data")
    end
  end

  test "until_done rules that emit a next step are rejected in both locales" do
    original = @rule.attributes.slice("data")
    payload = { "on" => "comment_created", "handler" => { "type" => "agent" },
                "emits" => "workflow_step_completed", "run" => { "mode" => "until_done" } }
    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      patch rule_path(@rule), params: { workflow_rule: payload }, as: :json
      assert_response :unprocessable_entity
      assert_equal [ I18n.t("collavre.workflow.rule.errors.until_done_emits", locale: locale) ], response.parsed_body.fetch("errors")
      assert_equal original, @rule.reload.attributes.slice("data")
    end
  end

  test "execution topic accepts the character limit after trimming" do
    [ "a" * 255, "한" * 255, "  " + "한" * 255 + "  " ].each do |name|
      patch rule_path(@rule), params: { workflow_rule: @payload.merge("topic_name" => name) }, as: :json
      assert_response :success
    end
  end

  test "pre_dispatch rules save with content and reject an empty context in both locales" do
    valid = { "on" => "pre_dispatch", "handler" => { "type" => "context", "content" => "Follow the topic rules." } }
    patch rule_path(@rule), params: { workflow_rule: valid }, as: :json
    assert_response :success
    assert_equal valid, @rule.reload.data.fetch("workflow_rule")

    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      empty = { "on" => "pre_dispatch", "handler" => { "type" => "context", "content" => "" } }
      patch rule_path(@rule), params: { workflow_rule: empty }, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("errors"), I18n.t("collavre.workflow.rule.errors.context_content_missing", locale: locale)
      assert_equal valid, @rule.reload.data.fetch("workflow_rule")
    end
  end

  test "archived rules, rules under archived, inbox or rule parents and root rules cannot be updated" do
    nested = create_workflow_rule(parent: @rule)
    archived = create_workflow_rule(parent: @workflow, archived_at: Time.current)
    linked = create_workflow_creative(description: "Rule link", parent: @workflow, origin: @rule)
    root_rule = create_workflow_rule(parent: nil)
    inbox_rule = create_workflow_rule(parent: Creative.inbox_for(@user))
    plain = create_workflow_creative(description: "Plain", parent: @workflow)
    [ nested, archived, linked, root_rule, inbox_rule, plain ].each do |creative|
      patch rule_path(creative), params: { workflow_rule: @payload }, as: :json
      assert_response :unprocessable_entity
      assert_equal I18n.t("collavre.workflow.editor.errors.not_direct_rule"), response.parsed_body.fetch("error")
    end

    @workflow.update!(archived_at: Time.current)
    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    assert_response :unprocessable_entity
  end

  test "rule errors are localized in Korean" do
    plain = create_workflow_creative(description: "Plain", parent: @workflow)

    patch rule_path(plain), params: { workflow_rule: @payload }, headers: { "Accept-Language" => "ko" }, as: :json

    assert_response :unprocessable_entity
    assert_equal I18n.t("collavre.workflow.editor.errors.not_direct_rule", locale: :ko), response.parsed_body.fetch("error")
    assert_match(/[가-힣]/, response.parsed_body.fetch("error"))
  end

  test "write permission cannot update rules" do
    writer = users(:two)
    share(@workflow, writer, :write)
    sign_in_as writer, password: "password"
    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    assert_response :forbidden
  end

  # A rule applies wherever its document is connected as context, so a user
  # with admin on just the rule must not repurpose a document others rely on.
  test "rule admin cannot update without admin permission on the containing document" do
    rule_admin = users(:two)
    share(@workflow, rule_admin, :write)
    share(@rule, rule_admin, :admin)
    original = @rule.data.deep_dup
    sign_in_as rule_admin, password: "password"

    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json

    assert_response :forbidden
    assert_equal original, @rule.reload.data
  end

  test "unauthenticated updates require sign in" do
    sign_out
    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    assert_redirected_to new_session_path
  end

  %i[en ko].each do |locale|
    test "invalid Liquid updates return localized errors without mutations in #{locale}" do
      original = @rule.data.deep_dup
      [ "{% if", "{% if comment.content %}true", "comment.content ==" ].each do |expression|
        payload = @payload.merge("when" => { "liquid" => expression })
        patch rule_path(@rule), params: { workflow_rule: payload }, headers: { "Accept-Language" => locale.to_s }, as: :json
        assert_response :unprocessable_entity
        expected = I18n.t("collavre.workflow.rule.errors.invalid_liquid", locale: locale)
        assert_equal [ expected ], response.parsed_body.fetch("errors")
        refute_match(/translation missing/i, expected)
        assert_equal original, @rule.reload.data
      end
    end
  end

  test "valid Liquid shorthand and templates preserve advisory data" do
    [ "  comment.content contains 'deploy'  ", "  {% if comment.content %}true{% endif %}  " ].each do |expression|
      payload = @payload.merge("when" => { "liquid" => expression, "future_condition" => { "keep" => true } },
                               "emits" => "future_event")
      patch rule_path(@rule), params: { workflow_rule: payload }, as: :json
      assert_response :success
      assert_equal payload, @rule.reload.data.fetch("workflow_rule")
      assert_equal 2, response.parsed_body.fetch("errors").length
    end
  end

  test "fatal and malformed payloads fail without mutations" do
    invalid = [ nil, [], "{}", true, { "on" => "unknown", "handler" => { "type" => "none" } },
                @payload.merge("when" => { "source" => "cron" }),
                @payload.merge("handler" => { "type" => "agent", "agent_ids" => [ "1" ] }) ]
    original = @rule.data.deep_dup
    invalid.each do |payload|
      patch rule_path(@rule), params: { workflow_rule: payload }, as: :json
      assert_response :unprocessable_entity
      assert response.parsed_body.fetch("errors").any?
      assert_equal original, @rule.reload.data
    end
  end

  test "agent warnings flag only unavailable agents, not permissions on the rule" do
    visible = users(:ai_bot)
    visible.update!(created_by_id: @user.id)
    private_agent = users(:three)
    private_agent.update!(llm_vendor: "google", searchable: false, name: "Private agent secret")
    payload = { "on" => "comment_created", "handler" => { "type" => "agent", "agent_ids" => [ visible.id, private_agent.id ] } }

    patch rule_path(@rule), params: { workflow_rule: payload }, as: :json

    assert_response :success
    assert_equal [ I18n.t("collavre.workflow.editor.agent_unavailable") ], response.parsed_body.fetch("warnings")
    assert_not_includes response.body, "Private agent secret"

    # The visible agent has no permission on the rule; where the rule applies
    # is checked when a creative adds it as a context instead.
    payload["handler"]["agent_ids"] = [ visible.id ]
    patch rule_path(@rule), params: { workflow_rule: payload }, as: :json
    assert_empty response.parsed_body.fetch("warnings")
  end

  test "non-emitting handlers warn about a configured emits value" do
    patch rule_path(@rule), params: { workflow_rule: @payload.merge("emits" => "workflow_step_completed") }, as: :json

    assert_response :success
    assert_equal [ I18n.t("collavre.workflow.runtime.non_emitting") ], response.parsed_body.fetch("warnings")
  end

  test "updates payload while preserving unrelated metadata and title" do
    @rule.update!(data: @rule.data.merge("custom" => { "keep" => true }))
    patch rule_path(@rule), params: { workflow_rule: @payload, description: "Ignored" }, as: :json
    assert_response :success
    assert_equal @payload, @rule.reload.data.fetch("workflow_rule")
    assert_equal({ "keep" => true }, @rule.data.fetch("custom"))
    assert_equal "workflow_rule", @rule.data.fetch("kind")
    assert_equal "Workflow rule", @rule.description
    assert_equal @payload, response.parsed_body.fetch("rule")
  end

  test "stale rule updates preserve newly committed metadata" do
    stale = Creative.find(@rule.id)
    latest = @rule.data.merge("context_ids" => [ @workflow.id ], "custom" => "keep")
    Creative.where(id: @rule.id).update_all(data: latest)
    Creative.stub(:find, stale) do
      patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    end
    assert_response :success
    assert_equal latest.merge("workflow_rule" => @payload), @rule.reload.data.except(Collavre::Workflow::HookAuthorization::KEY)
    assert Collavre::Workflow::HookAuthorization.new(@rule).author, "the save stamps the rule"
  end

  test "updating workflow metadata does not leave an empty history change set" do
    assert_no_difference -> { Collavre::CreativeChangeSet.count } do
      patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    end

    assert_response :success
    assert_equal @payload, @rule.reload.data.fetch("workflow_rule")
    assert_empty Collavre::CreativeChange.where(creative_id: @rule.id)
  end

  test "advisory diagnostics allow save and remain visible" do
    @payload["when"] = { "future_condition" => "keep" }
    @payload["emits"] = "future_event"
    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    assert_response :success
    assert_equal true, response.parsed_body.fetch("valid")
    assert_equal 2, response.parsed_body.fetch("errors").length
    assert_equal @payload, @rule.reload.data.fetch("workflow_rule")
  end

  test "model validation failure preserves the stored rule and returns actionable errors" do
    # Simulate an imported legacy row that no longer satisfies model validation.
    @rule.update_column(:description, "")
    original = @rule.reload.data.deep_dup
    assert_not @rule.valid?
    expected_errors = @rule.errors.full_messages

    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json

    assert_response :unprocessable_entity
    assert_equal expected_errors, response.parsed_body.fetch("errors")
    assert_equal original, @rule.reload.data
    assert_equal "", @rule.description
  end

  test "document admin cannot update a separately denied rule" do
    admin = users(:two)
    share(@workflow, admin, :admin)
    share(@rule, admin, :no_access)
    sign_in_as admin, password: "password"
    patch rule_path(@rule), params: { workflow_rule: @payload }, as: :json
    assert_response :forbidden
  end

  test "linked child with its own rule metadata edits the direct row without mutating origin" do
    linked = create_workflow_rule(parent: @workflow, origin: @rule)
    original = @rule.data.deep_dup

    patch rule_path(linked), params: { workflow_rule: @payload }, as: :json
    assert_response :success
    assert_equal @payload, linked.reload.data.fetch("workflow_rule")
    assert_equal original, @rule.reload.data
  end

  private

  def workflow_path(creative)
    "/creatives/#{creative.id}/workflow"
  end

  def rule_path(creative)
    "/creatives/#{creative.id}/workflow_rule"
  end

  def share(creative, user, permission)
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: user, permission: permission)
    end
  end
end
