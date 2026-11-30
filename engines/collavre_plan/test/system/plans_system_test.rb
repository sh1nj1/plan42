require_relative "../application_system_test_case"

class PlansSystemTest < CollavrePlanSystemTestCase
  setup do
    @user = User.create!(
      email: "plans-user@example.com",
      password: SystemHelpers::PASSWORD,
      name: "Planner",
      email_verified_at: Time.current,
      notifications_enabled: false,
      )

    resize_window_to
    sign_in_via_ui(@user)
  end


  test "plans menu works after workspace creative navigation" do
    @user.update!(creative_workspace_enabled: true, system_admin: true)
    creative = Creative.create!(user: @user, description: "Navigation parent")
    Creative.create!(user: @user, parent: creative, description: "Navigation child")
    visit collavre.creatives_path
    assert_selector "turbo-frame#creative-workspace-content"

    page.execute_script("document.querySelector('.plans-menu-btn').dataset.navigationMarker = 'kept'")
    destination = collavre.creatives_path(id: creative.id)
    page.execute_script("window.Turbo.visit(arguments[0], { action: 'advance', frame: 'creative-workspace-content' })", destination)
    assert_current_path destination
    assert_selector "#creative-workspace-content", text: "Navigation child"
    assert_selector ".plans-menu-btn[data-navigation-marker='kept']", visible: :all

    find_all(".plans-menu-btn").first.click
    assert_selector "#plans-list-area", visible: :visible
    assert_selector "#plans-timeline[data-initialized='true']"
    find_all(".plans-menu-btn").first.click
    assert_no_selector "#plans-list-area", visible: :visible
  end

  test "set plan button opens the set plan modal in select mode" do
    creative = Creative.create!(user: @user, description: "Plan target parent")
    Creative.create!(user: @user, parent: creative, description: "Plan target child")
    visit collavre.creatives_path(id: creative.id)
    assert_selector "#creatives", text: "Plan target child"

    find("#select-creative-btn", visible: :all).execute_script("this.click()")
    find("#set-plan-btn", visible: :visible).click

    assert_selector "#set-plan-modal", visible: :visible
  end

  test "user can create a plan and see it on the timeline" do
    Creative.create!(user: @user, description: "Launch Creative")

    find_all(".plans-menu-btn").first.click

    # The menu inserts the form before attaching its input handlers.
    assert_selector "#plans-timeline[data-initialized='true']"

    # Click input to open search popup
    find("#plan-select-creative-input").click

    # Wait for popup to appear
    assert_selector "#link-creative-modal", visible: :visible, wait: 5

    fill_in "link-creative-search", with: "Launch Creative"
    find("#link-creative-results li", text: "Launch Creative", wait: 5).click

    within "#plans-list-area" do
      # Use ISO format for date inputs
      start_date = (Date.current - 7.days).strftime("%Y-%m-%d")
      target_date = Date.current.strftime("%Y-%m-%d")
      fill_in "plan-start-date", with: start_date
      fill_in "plan-target-date", with: target_date
      assert_selector "#add-plan-btn:not([disabled])", wait: 5
      click_button I18n.t("collavre.plans.add_plan")
    end

    assert_selector ".plan-label", text: /Launch Creative/, visible: :all, wait: 10
  end

  test "user can delete a plan" do
    creative = Creative.create!(user: @user, description: "Plan to be deleted")

    find_all(".plans-menu-btn").first.click

    # The menu inserts the form before attaching its input handlers.
    assert_selector "#plans-timeline[data-initialized='true']"

    # Click input to open search popup
    find("#plan-select-creative-input").click

    # Wait for popup to appear
    assert_selector "#link-creative-modal", visible: :visible, wait: 5

    fill_in "link-creative-search", with: "Plan to be deleted"
    find("#link-creative-results li", text: "Plan to be deleted", wait: 5).click

    within "#plans-list-area" do
      # Use ISO format for date inputs
      start_date = (Date.current - 7.days).strftime("%Y-%m-%d")
      target_date = Date.current.strftime("%Y-%m-%d")
      fill_in "plan-start-date", with: start_date
      fill_in "plan-target-date", with: target_date
      assert_selector "#add-plan-btn:not([disabled])", wait: 5
      click_button I18n.t("collavre.plans.add_plan")
    end

    # Wait for the plan to appear on the timeline (use visible: :all since plan might be outside visible scroll area)
    assert_selector ".plan-label", text: /Plan to be deleted/, visible: :all, wait: 10

    within "#plans-list-area" do
      # Find the plan bar and use JavaScript to click the delete button (more reliable)
      plan_bar = find(".plan-bar", text: /Plan to be deleted/, visible: :all)
      delete_btn = plan_bar.find(".delete-plan-btn", visible: :all)
      page.execute_script("arguments[0].click()", delete_btn)
    end

    # Native confirm() was replaced by an in-app modal dialog (dialog.js):
    # the Tauri desktop webview can't present native dialogs, so accept_alert
    # no longer applies. Click the dialog's (danger) confirm button instead.
    assert_selector ".modal-dialog", wait: 5
    find(".modal-dialog-btn-danger").click

    within "#plans-list-area" do
      assert_no_selector ".plan-label", text: /Plan to be deleted/, wait: 5
    end
  end
end
