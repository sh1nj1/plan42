require_relative "../application_system_test_case"

class MobileChatPopupHistoryTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(
      email: "mobile-chat-history@example.com",
      password: SystemHelpers::PASSWORD,
      name: "Mobile Chat",
      email_verified_at: Time.current,
      notifications_enabled: false,
      creative_workspace_enabled: true
    )
    @creative = Creative.create!(description: "Mobile chat creative", user: @user)
    @topic = Collavre::Topic.create!(creative: @creative, name: "Saved topic", user: @user)
    Collavre::UserCreativePreference.create!(creative: @creative, user: @user, last_topic: @topic)

    resize_window_to
    sign_in_via_ui(@user)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: 430, height: 800, deviceScaleFactor: 1, mobile: false)
    visit collavre.creatives_path
    assert_equal 430, page.evaluate_script("window.innerWidth")
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  test "reload restores the popup and topic and Back closes it on the same page" do
    assert_no_selector "#comments-popup"
    open_chat
    original_url = page.current_url
    depth = page.evaluate_script("history.length")

    2.times do
      page.refresh
      assert_saved_topic
      assert_equal depth, page.evaluate_script("history.length")
    end

    page.execute_script("document.body.dataset.backTest = 'same-document'")
    page.go_back
    assert_no_selector "#comments-popup"
    assert_current_path original_url, url: true
    assert_selector "body[data-back-test='same-document']"

    page.refresh
    assert_no_selector "#comments-popup"
  end

  test "reload restores the highlighted comment from a hash deep link" do
    target = Collavre::Comment.create!(creative: @creative, topic: @topic, user: @user, content: "Linked message")
    25.times do |index|
      Collavre::Comment.create!(creative: @creative, topic: @topic, user: @user, content: "Newer message #{index}")
    end
    visit collavre.creatives_path(id: @creative.id, anchor: "comment_#{target.id}")
    highlight = "#comments-popup #comment_#{target.id}[data-highlighted='true']"
    assert_selector highlight

    page.refresh
    assert_selector highlight
  end

  test "clicking a quote loads and highlights a source outside the latest messages" do
    content = ([ "Some old words here" ] + Array.new(70) { |index| "Source paragraph #{index}" }).join("\n\n")
    source = Collavre::Comment.create!(creative: @creative, topic: @topic, user: @user, content: content)
    25.times do |index|
      Collavre::Comment.create!(creative: @creative, topic: @topic, user: @user, content: "Newer message #{index}")
    end
    reply = Collavre::Comment.create!(creative: @creative, topic: @topic, user: @user,
      content: "> old words\n\nA reply", quoted_comment_id: source.id, quoted_text: "old words")

    open_chat
    quote = "#comment_#{reply.id} .comment-content blockquote"
    assert_selector quote
    assert_no_selector "#comment_#{source.id}", visible: :all

    find(quote).click

    assert_selector "#comment_#{source.id}.quote-source-selected"
    assert_selector "#{quote}.quote-trigger-active"
    passage_visible = <<~JS
      const [range] = CSS.highlights.get('quote-source') ?? []
      const passage = range?.getBoundingClientRect()
      const viewport = arguments[0].getBoundingClientRect()
      return range?.toString() === 'old words' && passage.top >= viewport.top && passage.bottom <= viewport.bottom
    JS
    assert_selector "#comments-list" do |list|
      page.evaluate_script("(function () { #{passage_visible} }).apply(null, arguments)", list)
    end
  end

  test "closing with X cleans up each popup entry" do
    initial_state = page.evaluate_script("history.state")
    page.execute_script(<<~JS)
      window.chatHistoryVisits = 0;
      document.addEventListener('turbo:visit', () => { window.chatHistoryVisits += 1; });
    JS
    popup_depth = nil
    2.times do
      open_chat
      assert page.evaluate_script("Boolean(history.state.collavreMobileChat)")
      current_depth = page.evaluate_script("history.length")
      popup_depth ||= current_depth
      assert_equal popup_depth, current_depth
      find("#close-comments-btn").click
      assert_no_selector "#comments-popup"
      assert_selector "body", wait: 5 do
        page.evaluate_script("!history.state.collavreMobileChat")
      end
      assert_equal initial_state, page.evaluate_script("history.state")
      assert_equal 0, page.evaluate_script("window.chatHistoryVisits")
    end

    page.refresh
    assert_no_selector "#comments-popup"
  end

  test "changing topics keeps one popup entry across reload and X closes it without a Turbo visit" do
    next_topic = Collavre::Topic.create!(creative: @creative, name: "Next topic", user: @user)
    visit collavre.creatives_path(topic_id: @topic.id)
    original_url = page.current_url
    open_chat
    depth = page.evaluate_script("history.length")

    find("#comments-popup .topic-tag", text: next_topic.name).click
    assert_selector "#comments-popup .topic-tag.active", text: next_topic.name
    assert_current_path collavre.creatives_path
    assert_selector "body" do
      Collavre::UserCreativePreference.find_by!(creative: @creative, user: @user).last_topic_id == next_topic.id
    end

    page.refresh
    assert_selector "#comments-popup .topic-tag.active", text: next_topic.name
    assert_equal depth, page.evaluate_script("history.length")

    page.execute_script("document.body.dataset.backTest = 'same-document'")
    find("#close-comments-btn").click
    assert_no_selector "#comments-popup"
    assert_current_path original_url, url: true
    assert_selector "body[data-back-test='same-document']"
    assert_nil page.evaluate_script("history.state.collavreMobileChat")
  end

  test "X closes a topic deep link without restoring the Turbo page" do
    path = collavre.creatives_path(id: @creative.id, topic_id: @topic.id)
    visit path
    assert_saved_topic

    page.execute_script(<<~JS)
      window.chatHistoryVisits = 0;
      document.addEventListener('turbo:visit', () => { window.chatHistoryVisits += 1; });
    JS
    find("#close-comments-btn").click
    assert_no_selector "#comments-popup"
    assert_current_path path
    assert_nil page.evaluate_script("history.state.collavreMobileChat")
    assert_equal 0, page.evaluate_script("window.chatHistoryVisits")
  end

  test "reopening after Turbo Back reuses the popup entry and X closes it locally" do
    open_chat
    original_url = page.current_url
    next_path = collavre.creatives_path(id: @creative.id)
    page.execute_script("Turbo.visit(arguments[0])", next_path)
    assert_current_path next_path
    assert_no_selector "#comments-popup"

    page.go_back
    assert_current_path original_url, url: true
    assert_no_selector "#comments-popup"
    assert page.evaluate_script("Boolean(history.state.collavreMobileChat)")

    open_chat
    page.execute_script("document.body.dataset.backTest = 'same-document'")
    find("#close-comments-btn").click
    assert_no_selector "#comments-popup"
    assert_current_path original_url, url: true
    assert_selector "body[data-back-test='same-document']"
    assert_nil page.evaluate_script("history.state.collavreMobileChat")
  end

  test "Back closes the popup when expanded to fullscreen" do
    open_chat
    original_url = page.current_url
    find(".comments-popup-fullscreen").click
    assert_selector "#comments-popup[data-fullscreen='true']"

    page.go_back
    assert_no_selector "#comments-popup"
    assert_current_path original_url, url: true
    assert_no_selector "body.chat-fullscreen"
  end

  private

  def open_chat
    within("#creative-#{@creative.id}") { find(".comments-btn").click }
    assert_saved_topic
  end

  def assert_saved_topic
    assert_selector "#comments-popup .topic-tag.active", text: "Saved topic"
  end
end
