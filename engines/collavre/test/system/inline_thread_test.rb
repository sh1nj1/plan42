require_relative "../application_system_test_case"

# Inline threads in the chat: ask about one block of a message, get the
# conversation under that block, and apply a proposed revision — all without a
# new message in the main chat.
class InlineThreadTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(
      email: "inline-thread@example.com", password: SystemHelpers::PASSWORD, name: "Thread Asker",
      email_verified_at: Time.current, notifications_enabled: false, creative_workspace_enabled: true,
      system_admin: true
    )
    @agent = User.create!(
      email: "inline-thread-agent@example.com", password: SystemHelpers::PASSWORD, name: "Planner",
      email_verified_at: Time.current, llm_vendor: "openai", llm_model: "gpt-test"
    )
    @creative = Creative.create!(description: "Inline thread plan", user: @user)
    @topic = @creative.main_topic(fallback_user: @user)
    @message = Comment.create!(creative: @creative, topic: @topic, user: @agent, skip_dispatch: true,
                               content: "Plan:\n\n- first step\n- second step")

    resize_window_to(1440, 900)
    sign_in_via_ui(@user)
  end

  def propose(content)
    review = Comment.create!(creative: @creative, user: @user, quoted_comment: @message, skip_dispatch: true,
                             inline_anchor: "ul1/li2:00000000", quoted_text: "second step", content: "make it final")
    reply = Comment.create!(creative: @creative, user: @agent, content: content, skip_dispatch: true,
                            **review.inline_reply_attributes)
    @message.reload.comment_versions.create!(content: content, version_number: 2, review_comment: review,
                                             base_version: review.inline_base_version, proposal_comment: reply)
  end

  test "asking about a block opens a thread under it and leaves the main chat alone" do
    visit collavre.creatives_path(id: @creative.id, open_comments: true)
    message = "#comment_#{@message.id}"
    assert_selector "#{message} .comment-content li[data-block-key]", count: 2, wait: 10

    find("#{message} .comment-content li", text: "first step").hover
    find("#{message} .inline-thread-toolbar button", text: I18n.t("collavre.comments.inline_thread.ui.ask")).click
    find("#{message} .inline-thread-input").fill_in(with: "Why first?").send_keys(:enter)

    assert_selector "#{message} li .inline-thread-panel .inline-thread-comment", text: "Why first?", wait: 10
    assert_selector "#comments-list > .comment-item", count: 1
    thread_comment = @creative.comments.inline_threads.sole
    assert_equal [ @message.id, "first step", "question" ],
                 [ thread_comment.quoted_comment_id, thread_comment.quoted_text, thread_comment.review_type ]

    find("#{message} .inline-thread-close").click
    assert_no_selector "#{message} .inline-thread-panel"
    assert_selector "#{message} li .inline-thread-badge", text: "1"
  end

  test "a link to a thread comment opens the thread it is in" do
    propose("Plan:\n\n- first step\n- final step")
    reply = @creative.comments.inline_threads.last
    visit collavre.creative_path(@creative, comment_id: reply.id)

    assert_selector "#comment_#{@message.id} li .inline-thread-panel #comment_#{reply.id}", wait: 10
    assert_selector "#comments-list > .comment-item", count: 1
  end

  test "applying a proposed revision makes it the message's next version, thread still attached" do
    propose("Plan:\n\n- first step\n- final step")
    visit collavre.creatives_path(id: @creative.id, open_comments: true)
    message = "#comment_#{@message.id}"

    find("#{message} .comment-content li", text: "second step").find(".inline-thread-badge").click
    assert_selector "#{message} .inline-proposal--pending ins", text: "- final step"
    find("#{message} .inline-proposal-apply").click

    assert_selector "#{message} .comment-content li", text: "final step", wait: 10
    assert_selector "#{message} .comment-version-indicator", text: "v2/2"
    assert_selector "#{message} li .inline-thread-panel .inline-proposal--applied"
    assert_no_selector "#{message} .inline-proposal-actions"
    assert_selector "#{message} li .inline-thread-badge--applied"
    assert_equal "Plan:\n\n- first step\n- final step", @message.reload.content
    assert_selector "#comments-list > .comment-item", count: 1
  end
end
