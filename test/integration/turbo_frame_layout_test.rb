require "test_helper"

# Turbo compares the data-turbo-track elements of a frame response that
# advances history with the current page. Any mismatch sets
# `view.forceReloaded`, which permanently disables Turbo's scroll restoration,
# so Back stops returning to the previous scroll position.
class TurboFrameLayoutTest < ActionDispatch::IntegrationTest
  FRAME_HEADERS = { "Turbo-Frame" => "creative-workspace-content" }.freeze

  setup do
    @user = users(:one)
    @creative = creatives(:root_parent)
    sign_in_as(@user, password: "password")
  end

  test "frame responses carry the same tracked head elements as full pages" do
    assert_frame_tracked_elements_match_full_page
  end

  test "tracked elements still match with admin default themes" do
    theme = UserTheme.create!(user: @user, name: "Default", variables: { "--surface-bg" => "#fff" })
    SystemSetting.create!(key: "default_light_theme_id", value: theme.id.to_s)
    Rails.cache.clear

    assert_includes assert_frame_tracked_elements_match_full_page.join, "default-theme-styles"
  end

  test "tracked elements still match with a personal custom theme" do
    theme = UserTheme.create!(user: @user, name: "Mine", variables: { "--surface-bg" => "#000" })
    @user.update!(theme: theme.id.to_s)

    assert_includes assert_frame_tracked_elements_match_full_page.join, "user-theme-styles"
  end

  private

  def assert_frame_tracked_elements_match_full_page
    get collavre.creatives_path(id: @creative.id)
    assert_response :success
    full_page = tracked_head_elements

    get collavre.creatives_path(id: @creative.id), headers: FRAME_HEADERS
    assert_response :success
    assert_select "turbo-frame#creative-workspace-content"

    assert_operator full_page.size, :>=, 2
    assert_equal full_page, tracked_head_elements
    full_page
  end

  def tracked_head_elements
    Nokogiri::HTML(response.body).css("head [data-turbo-track]").map { |node| node.to_html.squish }
  end
end
