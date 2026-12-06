require_relative "../application_system_test_case"

class TopicListPopupTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(
      email: "topic-list@example.com",
      password: SystemHelpers::PASSWORD,
      name: "TopicListUser",
      email_verified_at: Time.current,
      notifications_enabled: false
    )
    @creative = Creative.create!(description: "Root", user: @user)
    @active_topic   = Collavre::Topic.create!(name: "Alpha", creative: @creative, user: @user)
    @archived_topic = Collavre::Topic.create!(name: "Zeta", creative: @creative, user: @user)
    @archived_topic.archive!

    resize_window_to
    sign_in_via_ui(@user)
  end

  def open_comments_popup
    visit root_path
    assert_selector "#creative-#{@creative.id}", wait: 5
    creative_row = find("#creative-#{@creative.id}")
    creative_row.hover
    within("#creative-#{@creative.id}") do
      find(".comments-btn").click
    end
    assert_selector "#comments-popup", wait: 5
    # Wait for topics to finish loading (active topic tab appears)
    assert_selector "#comment-topics .topic-tag", text: "Alpha", wait: 10
    assert_docked_comments_loaded
  end

  test "dragging a topic into chat sends a link that opens the topic" do
    visit collavre.creatives_path(id: @creative.id, open_comments: true)
    assert_docked_comments_loaded
    find("#comment-topics .topic-all-messages").click
    source = find("#comment-topics .topic-tag[data-id='#{@active_topic.id}']")
    textarea = find("#new-comment-form textarea")
    href = "/creatives/#{@creative.id}?topic_id=#{@active_topic.id}"

    drag_and_drop_with_offset(source, textarea, 0, 0)
    assert_selector "#new-comment-form textarea" do |field|
      field.value == "[#Alpha](#{href}) "
    end
    # Rails omits the CSRF meta tag when forgery protection is disabled in tests.
    page.execute_script(<<~JS)
      if (!document.querySelector('meta[name="csrf-token"]')) {
        const meta = document.createElement('meta')
        meta.name = 'csrf-token'
        document.head.appendChild(meta)
      }
    JS
    find("#new-comment-form button[type='submit']").click

    link = find("#comments-popup a[href='#{href}']", text: "#Alpha")
    page.execute_script("document.getElementById('comments-popup').dataset.keptAcrossClick = 'true'")
    link.click
    assert_selector "#comment-topics .topic-tag.active[data-id='#{@active_topic.id}']"
    assert_selector "#comments-popup[data-kept-across-click='true']"
  end

  test "a chat link to another creative opens its referenced topic" do
    target = Creative.create!(description: "Target creative", user: @user)
    topic = Collavre::Topic.create!(name: "Target topic", creative: target, user: @user)
    href = "/creatives/#{target.id}?topic_id=#{topic.id}"
    message = @creative.comments.create!(user: @user, content: "[#Target topic](#{href})")
    visit collavre.creatives_path(id: @creative.id, open_comments: true)

    find(".topic-all-messages").click
    find("#comment_#{message.id} a[href='#{href}']").click

    assert_selector "#comments-popup[data-creative-id='#{target.id}']"
    assert_selector "#comment-topics .topic-tag.active[data-id='#{topic.id}']"
  end

  test "list button opens a searchable popup of active + archived topics" do
    open_comments_popup

    find("#comments-popup .topic-list-btn").click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5
    # Caged inside the chat box, not appended to <body>
    assert_selector "#comments-popup #topic-list-modal"

    within "#topic-list-modal" do
      assert_selector ".topic-list-item", text: "Alpha"
      assert_selector ".topic-list-item", text: "All Messages"
      # Archived topic present AND visually distinguished
      assert_selector ".topic-list-item--archived", text: "Zeta"
    end
  end

  test "list button toggles an open popup closed" do
    open_comments_popup

    button = find("#comments-popup .topic-list-btn")
    button.click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5
    assert_equal "true", button["aria-expanded"]

    button.click
    assert_no_selector "#topic-list-modal", visible: :visible
    assert_equal "false", button["aria-expanded"]
  end

  test "search filters the list" do
    open_comments_popup
    find("#comments-popup .topic-list-btn").click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5

    find("#topic-list-modal input").set("Alpha")
    within "#topic-list-modal" do
      assert_selector ".topic-list-item", text: "Alpha"
      assert_no_selector ".topic-list-item--archived"   # Zeta filtered out
    end
  end

  test "selecting a topic navigates to it and closes the popup" do
    open_comments_popup
    find("#comments-popup .topic-list-btn").click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5

    within "#topic-list-modal" do
      find("li.common-popup-item", text: "Alpha").click
    end

    # Popup closes and the bar marks the selected topic active
    assert_no_selector "#topic-list-modal", visible: :visible
    assert_selector "#comment-topics .topic-tag.active[data-id='#{@active_topic.id}']", wait: 5
  end

  test "an immediate browser reload restores the selected topic" do
    visit collavre.creative_path(@creative, open_comments: true)
    topic_tag = "#comment-topics .topic-tag[data-id='#{@active_topic.id}']"
    topic = find(topic_tag, wait: 10)
    assert_no_selector "#{topic_tag}.active"

    page.execute_script(<<~JS, topic)
      document.body.dataset.topicReloadTest = "before";
      arguments[0].click();
      window.location.reload();
    JS

    assert_no_selector "body[data-topic-reload-test]"
    assert_selector "#{topic_tag}.active", wait: 10
  end

  test "reload keeps the docked chat for a child of the selected creative" do
    child = Creative.create!(description: "Test", parent: @creative, user: @user)
    topic = Collavre::Topic.create!(name: "Discussion", creative: child, user: @user)
    visit collavre.creatives_path(id: @creative.id)
    popup = "#comments-popup[data-creative-id='#{child.id}']"
    topic_tag = "#comment-topics .topic-tag[data-id='#{topic.id}']"
    row = find("#creative-#{child.id}")
    row.hover
    row.find("[name='show-comments-btn']").click
    assert_selector popup
    tag = find(topic_tag, wait: 10)

    page.execute_script(<<~JS, tag)
      document.body.dataset.topicReloadTest = "before";
      arguments[0].click();
      window.location.reload();
    JS

    assert_no_selector "body[data-topic-reload-test]"
    assert_selector "[data-workspace-navigation-state][data-creative-id='#{@creative.id}']", visible: :all
    assert_selector "#{popup} #{topic_tag}.active", wait: 10
  end

  test "search box takes focus on a desktop viewport" do
    open_comments_popup
    find("#comments-popup .topic-list-btn").click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5

    assert_selector "#topic-list-modal input:focus", wait: 5
  end

  test "search box stays unfocused on a mobile viewport so the keyboard stays down" do
    # Resize before opening: the chat popup only picks up its mobile bottom-sheet
    # layout at open time, so a mid-flight resize would slide it off screen.
    resize_window_to(390, 844)
    open_comments_popup

    find("#comments-popup .topic-list-btn").click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5

    assert_no_selector "#topic-list-modal input:focus", wait: 5
  end

  test "scrolling down in the topic list keeps the mobile chat open" do
    resize_window_to(390, 844)
    open_comments_popup
    find("#comments-popup .topic-list-btn").click
    assert_selector "#topic-list-modal", visible: :visible, wait: 5

    page.execute_script(<<~JS)
      const item = document.querySelector('#topic-list-modal .common-popup-item');
      const start = new Touch({ identifier: 1, target: item, clientX: 20, clientY: 100 });
      const end = new Touch({ identifier: 1, target: item, clientX: 20, clientY: 180 });
      item.dispatchEvent(new TouchEvent('touchstart', { bubbles: true, touches: [start] }));
      item.dispatchEvent(new TouchEvent('touchend', { bubbles: true, changedTouches: [end] }));
    JS

    assert_selector "#comments-popup", visible: :visible
    assert_selector "#topic-list-modal", visible: :visible
  end
end
