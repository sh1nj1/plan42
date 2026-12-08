require_relative "../application_system_test_case"

class SlideApprovalSystemTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(email: "slide-approval@example.com", password: SystemHelpers::PASSWORD,
                         name: "Slide Approval User", email_verified_at: Time.current,
                         notifications_enabled: false, locale: "en")
    Collavre::Current.set(user: @user) do
      @deck = Creative.create!(user: @user, description: "Checkout deck", data: { "kind" => "deck" })
      @problem = Creative.create!(user: @user, parent: @deck, description: "Problem")
      @solution = Creative.create!(user: @user, parent: @deck, description: "Solution")
    end
    Creative.rebuild!
    resize_window_to(1400, 900)
    sign_in_via_ui(@user)
  end

  test "a writer approves a slide in the slide view and sees the deck's approval rate" do
    visit collavre.slide_view_creative_path(@deck)
    assert_selector "#slide-approval-rate", text: "0/2 approved", wait: 10
    assert_no_selector "#slide-approve-toggle"

    find("body").send_keys(:arrow_right)
    assert_selector "#slide-content", text: "Problem"
    toggle = find("#slide-approve-toggle", text: "Approve")
    assert_equal "false", toggle["aria-pressed"]
    toggle.click

    assert_selector "#slide-approve-toggle[aria-pressed='true']", text: "Approved", wait: 10
    assert_selector "#slide-approval-rate", text: "1/2 approved"
    assert_equal 1.0, @problem.reload.progress

    find("#slide-approve-toggle").click
    assert_selector "#slide-approve-toggle[aria-pressed='false']", text: "Approve", wait: 10
    assert_selector "#slide-approval-rate", text: "0/2 approved"
    assert_equal 0.0, @problem.reload.progress
  end
end
