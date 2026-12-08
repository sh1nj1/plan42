require_relative "../application_system_test_case"

class MobileChatScrollTest < ApplicationSystemTestCase
  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  test "a short list can scroll above floating chat" do
    verify_scroll(child_count: 4, workspace: false)
  end

  test "the last row in a long workspace list can scroll above floating chat" do
    verify_scroll(child_count: 20, workspace: true)
  end

  private

  def verify_scroll(child_count:, workspace:)
    user = User.create!(
      email: "mobile-chat-scroll@example.com",
      password: SystemHelpers::PASSWORD,
      name: "MobileChatScrollUser",
      email_verified_at: Time.current,
      creative_workspace_enabled: workspace
    )
    root = Creative.create!(description: "Root", user: user)
    children = Array.new(child_count) do |index|
      Creative.create!(description: "Child #{index}", user: user, parent: root)
    end

    sign_in_via_ui(user)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: 400, height: 800, deviceScaleFactor: 1, mobile: false)
    visit collavre.creative_path(root)

    row = "#creative-#{children.last.id}"
    first_row = "#creative-#{children.first.id}"
    default_padding = page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('main')).paddingBottom)")
    assert_selector row
    assert_equal 0, page.evaluate_script("document.scrollingElement.scrollHeight - innerHeight") unless workspace

    find(first_row).hover
    within(first_row) { find(".comments-btn").click }
    assert_chat_clearance(row, default_padding)

    page.execute_script("document.querySelector('#comments-popup').style.height = '350px'")
    assert_chat_clearance(row, default_padding)

    find(".comments-popup-fullscreen").click
    assert_selector "#comments-popup[data-fullscreen='true']"
    assert_equal default_padding, page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('main')).paddingBottom)")

    find(".comments-popup-fullscreen").click
    assert_chat_clearance(row, default_padding)
    find("#close-comments-btn").click
    assert_no_selector "#comments-popup.open"
    assert_equal default_padding, page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('main')).paddingBottom)")
  end

  def assert_chat_clearance(row, default_padding)
    assert_selector "#comments-popup.open" do |popup|
      page.evaluate_script(<<~JS, popup, row, default_padding)
        (() => {
          const [popup, selector, defaultPadding] = arguments
          const padding = parseFloat(getComputedStyle(document.querySelector('main')).paddingBottom)
          if (padding !== popup.offsetHeight + defaultPadding || popup.getBoundingClientRect().bottom > innerHeight + 1) return false

          const scroller = document.scrollingElement
          scroller.scrollTop = scroller.scrollHeight
          return document.querySelector(selector).getBoundingClientRect().bottom <= popup.getBoundingClientRect().top
        })()
      JS
    end
  end
end
