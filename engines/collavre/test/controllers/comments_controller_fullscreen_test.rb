require "test_helper"

# Reloading the browser while the chat popup is fullscreen requests
# CommentsController#fullscreen, which renders the creatives index view.
# Helpers that view uses must be available outside CreativesController.
class CommentsControllerFullscreenTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @creative = creatives(:tshirt)
    @user.update!(email_verified_at: Time.current)
    post session_path, params: { email: @user.email, password: "password" }
  end

  test "fullscreen renders the creative page with the chat popup auto-opened" do
    get fullscreen_creative_comments_path(@creative)

    assert_response :success
    assert_select "[data-auto-fullscreen='true']"
  end

  test "fullscreen renders when filter params are present" do
    get fullscreen_creative_comments_path(@creative), params: { search: "zzz-no-match" }

    assert_response :success
    assert_select "[data-auto-fullscreen='true']"
  end

  test "slide chat renders only the chat popup, without the creative list" do
    get fullscreen_creative_comments_path(@creative, slide_chat: 1)

    assert_response :success
    assert_select "#comments-popup[data-auto-fullscreen='true'][data-creative-id='#{@creative.id}']"
    assert_select ".slide-chat-page"
    assert_select "#creatives", count: 0
    assert_select ".creative-actions-row", count: 0
  end

  test "slide chat subscribes to creative tree updates without rendering the tree" do
    get fullscreen_creative_comments_path(@creative, slide_chat: 1)

    assert_response :success
    assert_select "turbo-cable-stream-source", minimum: 1
    assert_select "#creatives", count: 0
  end
end
