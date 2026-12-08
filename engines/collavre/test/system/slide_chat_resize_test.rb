require_relative "../application_system_test_case"

class SlideChatResizeTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(email: "slide-chat-resize@example.com", password: SystemHelpers::PASSWORD,
                         name: "Slide Chat User", email_verified_at: Time.current, notifications_enabled: false)
    @root = Creative.create!(user: @user, description: "<p>Deck</p>")
    Creative.create!(user: @user, parent: @root, description: "<p>Second slide</p>")
    Creative.rebuild!
    sign_in_via_ui(@user)
  end

  test "the chat opens wider by default without quoting the slide, and its divider resizes it" do
    resize_window_to(1600, 1000)
    visit collavre.slide_view_creative_path(@root)
    count_chat_ready_messages
    find("#slide-chat-toggle").click
    wait_for_chat_ready(1)

    # The default is 1.2x the former min(420px, 40vw).
    assert_in_delta 504, chat_width, 1
    within_frame(find(".slide-chat-frame")) do
      assert_selector "#comments-popup", visible: true
      assert_no_selector ".review-quote-chip"
    end
    find("body").send_keys(:arrow_right)
    assert_selector "#slide-counter", text: "2 / 2"
    within_frame(find(".slide-chat-frame")) { assert_no_selector ".review-quote-chip" }

    # Across the chat frame too: it must not swallow the pointer mid-drag.
    divider = find(".slide-chat-divider").native
    page.driver.browser.action.click_and_hold(divider).move_by(-100, 0).move_by(-100, 0).release.perform
    assert_in_delta 704, chat_width, 4
    assert_in_delta chat_width, slide_margin, 1
    stored = evaluate_script("localStorage.getItem('collavre:slide-chat-width')").to_i
    assert_in_delta 704, stored, 4

    find(".slide-chat-divider").send_keys(:arrow_right)
    assert_in_delta stored - 16, chat_width, 1

    visit collavre.slide_view_creative_path(@root)
    find("#slide-chat-toggle").click
    assert_in_delta stored - 16, chat_width, 1
  end

  private

  # The chat tells the slide view each time its input is ready to be quoted
  # into (lib/slide_chat_bridge); the slide view used to quote the slide then.
  def count_chat_ready_messages
    execute_script(<<~JS)
      window.chatReadyCount = 0;
      window.addEventListener('message', (event) => {
        if (event.data?.type === 'collavre:slide-chat:ready') window.chatReadyCount += 1;
      });
    JS
  end

  def wait_for_chat_ready(count)
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "chat not ready" if evaluate_script("window.chatReadyCount") < count
    end
  end

  def chat_width
    evaluate_script("document.getElementById('slide-chat').getBoundingClientRect().width")
  end

  def slide_margin
    evaluate_script("parseFloat(getComputedStyle(document.getElementById('slide-view')).marginRight)")
  end
end
