# frozen_string_literal: true

require_relative "../application_system_test_case"
require_relative "../support/workflow_creative_helper"

class WorkflowRuleInlineEditorTest < ApplicationSystemTestCase
  include WorkflowCreativeHelper

  setup do
    @user = users(:one)
    @user.update!(locale: "en", email_verified_at: Time.current)
    @document = create_rule_container(description: "Automation")
    @item = create_workflow_creative(description: "New task handler", parent: @document)
    resize_window_to
    sign_in_via_ui(@user, password: "password")
  end

  test "a child becomes a rule, starts from a template and saves panel edits" do
    open_editor(@item)
    assert_no_selector "[data-workflow-rule-panel]", visible: true
    fill_in "inline-creative-type", with: "Work"
    find("#inline-creative-type").send_keys(:enter)

    # The type change rides the inline editor's autosave debounce.
    within find("[data-workflow-rule-panel]", wait: 10) do
      assert_selector "[data-template]", minimum: 1
      assert_no_selector "[data-role=controls]", visible: true
      click_button I18n.t("collavre.workflow.editor.panel.templates.child_added.title")
      assert_text I18n.t("collavre.workflow.editor.panel.saved")
      assert_selector "[data-role=controls]", visible: true
    end
    rule = @item.reload.data.fetch("workflow_rule")
    assert_equal "workflow_rule", @item.creative_type
    assert_equal "child_added", rule.fetch("on")
    assert_equal({ "mode" => "until_done", "max" => 10, "cooldown" => 30 }, rule.fetch("run"))
    assert_field "inline-creative-type", disabled: true

    within "[data-workflow-rule-panel]" do
      find("summary", text: I18n.t("collavre.workflow.editor.panel.advanced")).click
      find("[data-field='when.liquid']").set("{% if")
      find("[data-field='topic_name']").click
      assert_selector "[data-role=errors]", text: I18n.t("collavre.workflow.rule.errors.invalid_liquid")
    end
    assert_equal rule, @item.reload.data.fetch("workflow_rule")
  end

  test "an existing rule opens its settings under the rich text" do
    rule = create_workflow_rule(parent: @document, description: "Review PRs",
                                handler: { "type" => "agent", "agent_ids" => [] })
    open_editor(rule)

    within "[data-workflow-rule-panel]" do
      assert_select I18n.t("collavre.workflow.editor.panel.when"),
                    selected: I18n.t("collavre.workflow.editor.panel.events.comment_created")
      assert_checked_field I18n.t("collavre.workflow.editor.panel.auto")
      select I18n.t("collavre.workflow.editor.panel.events.child_added"), from: I18n.t("collavre.workflow.editor.panel.when")
      assert_text I18n.t("collavre.workflow.editor.panel.saved")
    end
    assert_equal "child_added", rule.reload.data.dig("workflow_rule", "on")
  end

  test "a post_response tool rule shows its tool fields and hides routing options" do
    rule = create_workflow_rule(parent: @document, description: "Watch PRs", event: "post_response",
                                handler: { "type" => "tool", "name" => "pr_monitor" })
    open_editor(rule)

    within "[data-workflow-rule-panel]" do
      assert_field I18n.t("collavre.workflow.editor.panel.tool_name"), with: "pr_monitor"
      find("summary", text: I18n.t("collavre.workflow.editor.panel.advanced")).click
      assert_selector "[data-field='when.judge']", visible: true
      assert_no_selector "[data-field='topic_seed']", visible: true
      assert_no_selector "[data-field='run.until_done']", visible: true
    end
  end

  private

  def open_editor(creative)
    visit collavre.creative_path(@document)
    row = find("#creative-#{creative.id}")
    row.hover
    row.find(".edit-inline-btn").click
    assert_selector "[data-editor-ready=true] .lexical-content-editable:focus"
  end
end
