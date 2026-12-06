require_relative "../application_system_test_case"

# Saving an AI agent used to push a new history entry and land on a fixed page,
# so the browser back button walked back into the edit form instead of the list
# the user opened it from.
class AiAgentEditBackNavigationTest < ApplicationSystemTestCase
  setup do
    @admin = User.create!(
      email: "ai-back-nav@example.com",
      password: SystemHelpers::PASSWORD,
      name: "AI Back Nav",
      email_verified_at: Time.current,
      notifications_enabled: false,
      system_admin: true
    )
    @agent = User.create!(
      email: "back-nav-bot@ai.local",
      password: SecureRandom.hex(36),
      name: "Back Nav Bot",
      system_prompt: "Be helpful",
      llm_vendor: "google",
      llm_model: "gemini-1.5-pro",
      email_verified_at: Time.current,
      created_by_id: @admin.id
    )

    resize_window_to
    sign_in_via_ui(@admin)
  end

  test "saving an ai agent returns to the user list and back does not reopen the form" do
    visit collavre.users_path
    click_link @agent.name
    assert_current_path collavre.edit_ai_user_path(@agent)

    click_button I18n.t("common.save")

    assert_current_path collavre.users_path
    page.go_back
    assert_current_path collavre.users_path
  end

  test "non-owner profile uses the existing form with disabled fields and no connection settings" do
    @admin.update!(system_admin: false)
    @agent.update!(created_by_id: nil, searchable: true, llm_api_key: "hidden-profile-secret")

    visit collavre.user_path(@agent)
    assert_current_path collavre.edit_ai_user_path(@agent)
    assert_field "user_name", with: @agent.name, disabled: true
    assert_field "user_system_prompt", with: @agent.system_prompt, disabled: true
    assert_button I18n.t("common.save"), disabled: true
    assert_no_selector "#user_llm_vendor", visible: :all
    assert_no_selector "#user_llm_api_key", visible: :all
    assert_no_text "hidden-profile-secret"
  end

  # Opening the form from the profile's user management tab used to leave the
  # edit form on screen after going back: switching tabs overwrote the history
  # entry's Turbo state, so Turbo skipped the restore and only the URL changed.
  test "backing out of the ai agent form restores the user management tab" do
    Collavre::Contact.ensure(user: @admin, contact_user: @agent)

    visit collavre.user_path(@admin)
    # The server renders the buttons before Stimulus binds their click actions.
    assert_selector '[data-controller~="tabs"]', wait: 10 do |tabs|
      page.evaluate_script('!!window.Stimulus?.getControllerForElementAndIdentifier(arguments[0], "tabs")', tabs)
    end
    click_button I18n.t("collavre.users.tabs.user_management")
    assert_selector ".tab-panel.active[data-tab-name='contacts']"
    contacts_path = collavre.user_path(@admin, tab: "contacts")
    assert_current_path contacts_path

    click_link I18n.t("collavre.users.edit_ai.link")
    assert_current_path collavre.edit_ai_user_path(@agent)

    edit_form = "form[action='#{collavre.update_ai_user_path(@agent)}']"
    assert_selector edit_form

    page.go_back

    assert_current_path contacts_path
    assert_no_selector edit_form
    assert_selector ".tab-panel.active[data-tab-name='contacts']"
  end
end
