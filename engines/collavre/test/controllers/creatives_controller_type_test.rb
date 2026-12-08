# frozen_string_literal: true

require "test_helper"
require_relative "../support/workflow_creative_helper"

class CreativesControllerTypeTest < ActionDispatch::IntegrationTest
  include WorkflowCreativeHelper

  setup do
    @user = users(:one)
    sign_in_as @user, password: "password"
    @creative = create_workflow_creative(description: "Original")
  end

  test "saves body and type together without publishing an event" do
    assert_no_difference "Collavre::Workflow::Execution.count" do
      change_type("milestone")
    end
    assert_response :success
    assert_equal "milestone", response.parsed_body["creative_type"]
    assert_equal "milestone", @creative.reload.creative_type
    assert_equal "Edited", @creative.description
    get creative_path(@creative), as: :json
    assert_equal "milestone", response.parsed_body["creative_type"]
  end

  test "workflow is an ordinary free-form classification without a rule editor" do
    change_type("workflow")
    assert_response :success
    assert_equal "workflow", @creative.reload.creative_type
    change_type("")
    assert_response :success
    get edit_creative_path(@creative)
    assert_response :success
    assert_select "[data-controller='creatives--workflow-rule']", count: 0
  end

  test "normalizes custom classifications and removes kind for general" do
    change_type("  ＰＲＯＪＥＣＴ   Plan  ")
    assert_response :success
    assert_equal "project plan", @creative.reload.creative_type
    change_type("PROJECT PLAN")
    assert_response :success
    assert_equal "project plan", @creative.reload.creative_type
    change_type("")
    assert_response :success
    assert_not @creative.reload.data.key?("kind")
  end

  test "maximum length and whitespace general are accepted" do
    change_type("가" * 64)
    assert_response :success
    change_type("   ")
    assert_response :success
    assert_equal "", @creative.reload.creative_type
  end

  test "invalid inputs reject body and type atomically in both languages" do
    [ "en", "ko" ].each do |locale|
      @user.update!(locale: locale)
      [ nil, [], {}, 4, "x" * 65, "bad\u0000type", "bad\ntype" ].each do |value|
        patch creative_path(@creative), params: { creative: { description: "Rejected", creative_type: value } }, headers: { "Accept-Language" => locale }, as: :json
        assert_response :unprocessable_entity
        assert_equal "Original", @creative.reload.description
        assert_equal "", @creative.creative_type
        assert_equal [ I18n.t("collavre.creatives.types.errors.invalid", locale: locale) ], response.parsed_body["errors"]
      end
    end
  end

  test "admins convert a childless child into a rule, which then leaves the parent's progress" do
    parent = create_rule_container(description: "Parent")
    done = create_workflow_creative(description: "Done", parent: parent, progress: 1.0)
    child = create_workflow_creative(description: "Child", parent: parent)
    assert_in_delta 0.5, parent.reload.progress
    patch creative_path(child), params: { creative: { creative_type: "ＷＯＲＫＦＬＯＷ＿ＲＵＬＥ" } }, as: :json
    assert_response :success
    assert_equal "workflow_rule", response.parsed_body["creative_type"]
    assert_equal "\u26A1", response.parsed_body["type_icon"]
    assert_equal I18n.t("collavre.creatives.types.workflow_rule"), response.parsed_body["type_icon_label"]
    assert child.reload.workflow_rule?
    assert_in_delta done.progress, parent.reload.progress
    change = { creative: { creative_type: "project" } }
    patch creative_path(child), params: change, as: :json
    assert_response :unprocessable_entity
    assert child.reload.workflow_rule?
  end

  test "rule conversion is refused for writers, roots, inbox children, and creatives with children" do
    parent = create_rule_container(description: "Parent")
    child = create_workflow_creative(description: "Child", parent: parent)
    grandchild = create_workflow_creative(description: "Grandchild", parent: parent)
    create_workflow_creative(description: "Nested", parent: child)
    inboxed = create_workflow_creative(description: "Inboxed", parent: Creative.inbox_for(@user))
    [ @creative, inboxed, child ].each do |creative|
      patch creative_path(creative), params: { creative: { creative_type: "workflow_rule" } }, as: :json
      assert_response :unprocessable_entity
      assert_equal [ I18n.t("collavre.creatives.types.errors.incompatible") ], response.parsed_body["errors"]
      assert_not creative.reload.workflow_rule?
    end
    share(parent, users(:two), :write)
    sign_in_as users(:two), password: "password"
    patch creative_path(grandchild), params: { creative: { creative_type: "workflow_rule" } }, as: :json
    assert_response :unprocessable_entity
    assert_equal [ I18n.t("collavre.creatives.types.errors.admin_required") ], response.parsed_body["errors"]
  end

  test "admins create rules directly under an ordinary document" do
    post creatives_path, params: { creative: { parent_id: @creative.id, description: "Rule", creative_type: "workflow_rule" } }, as: :json
    assert_response :success
    assert Creative.find(response.parsed_body["id"]).workflow_rule?
  end

  test "type editor receives protection from the registry" do
    get creatives_path
    assert_response :success
    editor = css_select("[data-creative-type-editor]").first
    assert_equal({ "inbox" => "both", "workflow_rule" => "one_way", "pdd_template" => "both" },
                 JSON.parse(editor["data-type-protection"]))
    assert_equal Collavre::CreativeTypes.protected_labels, JSON.parse(editor["data-protected-labels"])
    assert_equal [ "", "workflow_rule", "deck", "slide" ], JSON.parse(editor["data-options"]).map { |option| option["value"] }
  end

  test "changing the type to deck links the PDD template, and children become slides" do
    change_type("deck")
    assert_response :success
    assert_equal [ Collavre::Pdd::Template.find(@user).id ], @creative.reload.system_context_ids

    post creatives_path, params: { creative: { parent_id: @creative.id, description: "Problem" } }, as: :json
    assert_response :success
    assert Creative.find(response.parsed_body["id"]).slide?
  end

  test "the PDD template type cannot be entered" do
    change_type("pdd_template")
    assert_response :unprocessable_entity
  end

  test "system discriminators cannot be entered including normalized spellings" do
    %w[inbox INBOX workflow_rule ＷＯＲＫＦＬＯＷ＿ＲＵＬＥ].each do |value|
      change_type(value)
      assert_response :unprocessable_entity
      assert_equal "Original", @creative.reload.description
    end
  end

  test "system discriminators cannot be left but unchanged body updates work" do
    %w[inbox workflow_rule].each do |value|
      @creative.update!(data: { "kind" => value })
      change_type("")
      assert_response :unprocessable_entity
      assert_equal value, @creative.reload.creative_type
      change_type(value)
      assert_response :success
      assert_equal "Edited", @creative.reload.description
    end
  end

  test "rule settings including empty values block type changes" do
    [ nil, {}, { "on" => "comment_created" } ].each do |config|
      [ "", "project" ].each do |current|
        @creative.update!(data: { "kind" => current, "workflow_rule" => config })
        before = @creative.data.deep_dup
        change_type(current.empty? ? "project" : "")
        assert_response :unprocessable_entity
        assert_equal before, @creative.reload.data
      end
    end
  end

  test "documents holding rules change type freely and keep their rules" do
    rule = create_workflow_rule(parent: @creative, archived_at: Time.current)
    active_rule = create_workflow_rule(parent: @creative)
    @creative.update!(data: { "workflow" => { "mode" => "on" } })
    change_type("project")
    assert_response :success
    assert_equal "project", @creative.reload.creative_type
    assert [ rule, active_rule ].all? { |creative| creative.reload.workflow_rule? && creative.parent_id == @creative.id }
  end

  test "writer can classify but cannot turn a child into a rule" do
    share(@creative, users(:two), :write)
    child = create_workflow_creative(description: "Child", parent: @creative)
    sign_in_as users(:two), password: "password"
    change_type("project")
    assert_response :success
    patch creative_path(child), params: { creative: { creative_type: "workflow_rule" } }, as: :json
    assert_response :unprocessable_entity
    assert_equal [ I18n.t("collavre.creatives.types.errors.admin_required") ], response.parsed_body["errors"]
  end

  test "reader and anonymous cannot change body or type" do
    share(@creative, users(:two), :read)
    sign_in_as users(:two), password: "password"
    change_type("project")
    assert_response :forbidden
    assert_equal "Original", @creative.reload.description
    sign_out
    change_type("project")
    assert_redirected_to new_session_path
  end

  test "linked writes update origin and rejected requests roll back placement too" do
    linked = create_workflow_creative(description: "Link", origin: @creative)
    patch creative_path(linked), params: { creative: { creative_type: "project", description: "Linked edit" } }, as: :json
    assert_response :success
    assert_equal "project", @creative.reload.creative_type
    assert_equal "Linked edit", @creative.description
    parent = create_workflow_creative(description: "Parent")
    patch creative_path(linked), params: { creative: { parent_id: parent.id, creative_type: "inbox", description: "Rejected" } }, as: :json
    assert_response :unprocessable_entity
    assert response.parsed_body["errors"].any?
    assert_nil linked.reload.parent_id
    assert_equal "Linked edit", @creative.reload.description
  end

  test "private linked placement cannot edit a readable origin" do
    linked = create_workflow_creative(description: "Link", origin: @creative, user: users(:two))
    patch creative_path(linked), params: { creative: { creative_type: "project" } }, as: :json
    assert_response :forbidden
    assert_equal "", @creative.reload.creative_type
  end

  test "archived and externally managed types cannot change" do
    @creative.update!(archived_at: Time.current)
    change_type("project")
    assert_response :unprocessable_entity
    @creative.update!(archived_at: nil, data: { "source" => { "type" => "type-test" } })
    Creative.register_read_only_source("type-test")
    patch creative_path(@creative), params: { creative: { creative_type: "project" } }, as: :json
    assert_response :unprocessable_entity
  ensure
    Creative.read_only_source_types.delete("type-test")
  end

  test "archived linked placement rejects origin type changes atomically in both languages" do
    linked = create_workflow_creative(description: "Link", origin: @creative, archived_at: Time.current)
    parent = create_workflow_creative(description: "Parent")
    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      patch creative_path(linked), params: { creative: { parent_id: parent.id, description: "Rejected", creative_type: "project" } }, as: :json
      assert_response :unprocessable_entity
      assert_equal [ I18n.t("collavre.creatives.types.errors.read_only", locale: locale) ], response.parsed_body["errors"]
      assert_equal "Original", @creative.reload.description
      assert_equal "", @creative.creative_type
      assert_nil linked.reload.parent_id
    end
  end

  test "active linked placement cannot change an archived origin type" do
    linked = create_workflow_creative(description: "Link", origin: @creative)
    @creative.update!(archived_at: Time.current)
    patch creative_path(linked), params: { creative: { creative_type: "project" } }, as: :json
    assert_response :unprocessable_entity
    assert_equal "", @creative.reload.creative_type
  end

  test "archived linked placement still allows an unchanged type with body edits" do
    linked = create_workflow_creative(description: "Link", origin: @creative, archived_at: Time.current)
    patch creative_path(linked), params: { creative: { description: "Body edit", creative_type: "" } }, as: :json
    assert_response :success
    assert_equal "Body edit", @creative.reload.description
    assert_equal "", @creative.creative_type
  end

  test "creates general and custom types, including workflow, while refusing system types" do
    [ "", "project", "workflow" ].each do |value|
      post creatives_path, params: { creative: { description: "New", creative_type: value } }, as: :json
      assert_response :success
      assert_equal value, Creative.find(response.parsed_body["id"]).creative_type
    end
    post creatives_path, params: { creative: { description: "New", creative_type: "inbox" } }, as: :json
    assert_response :unprocessable_entity
  end

  test "new child rule requires parent admin" do
    share(@creative, users(:two), :write)
    sign_in_as users(:two), password: "password"
    post creatives_path, params: { creative: { parent_id: @creative.id, description: "New", creative_type: "workflow_rule" } }, as: :json
    assert_response :unprocessable_entity
    post creatives_path, params: { creative: { parent_id: @creative.id, description: "New", creative_type: "workflow" } }, as: :json
    assert_response :success
  end

  test "metadata still cannot overwrite kind" do
    @creative.update!(data: { "kind" => "project" })
    patch update_metadata_creative_path(@creative), params: { data: { kind: "inbox" }.to_json }, as: :json
    assert_response :success
    assert_equal "project", @creative.reload.creative_type
  end

  test "stale body and metadata requests preserve a newly committed type" do
    [ :body, :metadata ].each do |request|
      @creative.update!(data: {})
      stale = Creative.find(@creative.id)
      Creative.where(id: @creative.id).update_all(data: { "kind" => "project" })
      Creative.stub(:find, stale) do
        if request == :body
          patch creative_path(@creative), params: { creative: { description: "New body", content_type_input: "markdown", markdown_source: "New body" } }, as: :json
        else
          patch update_metadata_creative_path(@creative), params: { data: { label: "New metadata" }.to_json }, as: :json
        end
      end
      assert_response :success
      assert_equal "project", @creative.reload.creative_type, "#{request} must preserve the committed type"
    end
  end

  test "stale linked context updates preserve the committed type and settings" do
    linked = create_workflow_creative(description: "Link", origin: @creative)
    stale_origin = linked.effective_origin
    latest = { "kind" => "project", "custom" => { "keep" => true }, "disabled_context_ids" => [ 123 ] }
    Creative.where(id: stale_origin.id).update_all(data: latest)

    Creative.stub(:find, linked) do
      patch update_contexts_creative_path(linked), params: { context_ids: [ 456 ], disabled_self_context: true }, as: :json
    end
    assert_response :success
    assert_equal latest.merge("context_ids" => [ 456 ], "disabled_self_context" => true), @creative.reload.data
    assert_nil linked.reload.data&.dig("context_ids")
  end

  test "metadata trigger flags are plain data and post no notice" do
    assert_no_difference -> { Collavre::Comment.count } do
      patch update_metadata_creative_path(@creative), params: { data: { trigger: { on_child_enter: true } }.to_json }, as: :json
    end

    assert_response :success
    assert_equal true, @creative.reload.data.dig("trigger", "on_child_enter")
  end

  private

  def share(creative, user, permission)
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: user, permission: permission)
    end
  end

  def change_type(value)
    patch creative_path(@creative), params: { creative: { description: "Edited", creative_type: value } }, as: :json
  end
end
