# frozen_string_literal: true

require_relative "../application_system_test_case"
require_relative "../support/workflow_creative_helper"

class CreativeTypeEditorTest < ApplicationSystemTestCase
  include WorkflowCreativeHelper

  setup do
    @user = users(:one)
    @user.update!(locale: "en", email_verified_at: Time.current)
    @creative = create_workflow_creative(description: "Type selector test")
    resize_window_to
    sign_in_via_ui(@user, password: "password")
  end

  test "search selects workflow rule and the server enforces rule placement" do
    open_editor
    find(".lexical-content-editable").set("Edited body and type")
    fill_in "inline-creative-type", with: "Work"
    find("#inline-creative-type").send_keys(:enter)
    assert_field "inline-creative-type", with: "⚡ #{I18n.t("collavre.creatives.types.workflow_rule")}"
    find("#inline-close").click
    assert_selector "[role=alert]", text: I18n.t("collavre.creatives.types.errors.incompatible")
    assert_selector ".lexical-content-editable", text: "Edited body and type"
    assert_equal "", @creative.reload.creative_type
    assert_no_link I18n.t("collavre.creatives.types.workflow_rule")
  end

  test "custom addition saves immediately and reloads" do
    open_editor
    fill_in "inline-creative-type", with: "Project Plan"
    find("#inline-creative-type").send_keys(:escape)
    assert_field "inline-creative-type", with: "General"
    assert_equal "", @creative.reload.creative_type
    fill_in "inline-creative-type", with: "Project Plan"
    find("[role=option]", text: 'Add type "project plan"').click
    assert_field "inline-creative-type", with: "project plan"
    assert_type_saved "project plan"
    # The acknowledged type is the new baseline, so cancel has nothing to revert.
    click_button "Cancel type change"
    assert_field "inline-creative-type", with: "project plan"
    fill_in "inline-creative-type", with: "General"
    find("#inline-creative-type").send_keys(:enter)
    assert_field "inline-creative-type", with: "General"
    assert_type_saved ""
    fill_in "inline-creative-type", with: "Project Plan"
    find("#inline-creative-type").send_keys(:enter)
    assert_type_saved "project plan"
    find("#inline-close").click
    assert_no_selector "#inline-edit-form", visible: true
    page.document.synchronize(5, errors: [ Minitest::Assertion ]) do
      assert_equal "project plan", @creative.reload.creative_type
    end
    open_editor
    assert_field "inline-creative-type", with: "project plan"
    fill_in "inline-creative-type", with: "project"
    assert_selector "[role=option]", text: "project plan"
    assert_no_selector "[role=option]", text: 'Add type "project plan"'
    page.save_screenshot(Rails.root.join("tmp/creative-type-desktop.png"))
    resize_window_to(390, 844)
    assert_selector ".creative-type-editor .btn.btn-secondary"
    assert page.evaluate_script(<<~JS)
      (() => {
        const editor = document.querySelector('.creative-type-editor');
        const bounds = editor.getBoundingClientRect();
        return editor.scrollWidth <= editor.clientWidth &&
          bounds.right <= window.innerWidth &&
          getComputedStyle(editor).flexWrap === 'wrap';
      })()
    JS
    page.save_screenshot(Rails.root.join("tmp/creative-type-mobile.png"))
  end

  test "rejected reverse conversion retains body and type until repaired" do
    @creative.update!(data: { "kind" => "project", "workflow_rule" => { "on" => "comment_created" } })
    open_editor
    find(".lexical-content-editable").set("Keep this draft")
    fill_in "inline-creative-type", with: "General"
    find("#inline-creative-type").send_keys(:enter)
    find("#inline-close").click
    assert_selector "[role=alert]", text: I18n.t("collavre.creatives.types.errors.data_present")
    assert_selector ".lexical-content-editable", text: "Keep this draft"
    assert_field "inline-creative-type", with: "General"
    assert_equal "project", @creative.reload.creative_type
    click_button "Cancel type change"
    find("#inline-close").click
    assert_no_selector "#inline-edit-form", visible: true
    page.document.synchronize(5, errors: [ Minitest::Assertion ]) do
      assert_includes @creative.reload.effective_description, "Keep this draft"
    end
  end

  test "canceling an unsent type on a new blank row does not create a creative" do
    open_editor
    find("#inline-add").click
    assert_selector '#inline-edit-form-element[data-creative-id=""]'
    assert_selector "[data-editor-ready=true] .lexical-content-editable:focus"
    assert_no_difference "Creative.count" do
      # Select and cancel in one browser task, before the autosave debounce fires.
      page.execute_script <<~JS
        const input = document.getElementById('inline-creative-type');
        input.focus();
        input.value = 'Workflow';
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
        document.querySelector('[data-creative-type-editor] button').click();
      JS
      assert_field "inline-creative-type", with: "General"
      find("#inline-close").click
      assert_no_selector "#inline-edit-form", visible: true
    end
  end

  test "Korean labels and reserved inbox control" do
    @user.update!(locale: "ko")
    @creative.update!(data: { "kind" => "inbox" })
    open_editor
    assert_field "타입", disabled: true, with: "인박스"
    assert_button "타입 변경 취소", disabled: true
  end

  private

  # Type selections save immediately; wait for the client acknowledgment so a
  # following cancel compares against the saved baseline, not an in-flight one.
  def assert_type_saved(value)
    assert_selector "#inline-save-status[data-state=saved]"
    page.document.synchronize(5, errors: [ Minitest::Assertion ]) do
      assert_equal value, @creative.reload.creative_type
    end
  end

  def open_editor
    visit collavre.creatives_path
    row = find("#creative-#{@creative.id}")
    row.hover
    row.find(".edit-inline-btn").click
    assert_selector "[data-editor-ready=true] .lexical-content-editable:focus"
  end
end
