require "test_helper"

class UserThemesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user, password: "password")
  end

  test "theme generation usage is visible to its human requester" do
    factory = ->(**options) {
      Collavre::LlmUsage::Recorder.new(context: options.fetch(:context), vendor: options[:vendor], model: options[:model]).finish
      client = Object.new
      def client.chat(*) = '{"--surface-bg":"#ffffff"}'
      client
    }
    Collavre::AiClient.stub(:new, factory) do
      post collavre.user_themes_url, params: { description: "Snow" }
    end
    assert_response :redirect
    usage = Collavre::LlmUsage.last
    assert_equal @user.id, usage.requester_id
    assert_nil usage.agent_id
    assert_nil usage.owner_id
    assert_includes Collavre::LlmUsage.visible_to(@user), usage
  end

  test "should get index" do
    get collavre.user_themes_url
    assert_response :success
  end

  test "uses the in-app Turbo confirmation for theme deletion" do
    @user.user_themes.create!(name: "Forest", variables: { "--surface-bg" => "#0f2d1f" })

    get collavre.user_themes_url

    assert_select "form[data-turbo-confirm=?]", I18n.t("collavre.themes.confirm_delete") do
      assert_select "input[name='_method'][value='delete']"
      assert_select "button.btn-danger", text: I18n.t("collavre.themes.delete")
    end
    assert_select "button[onclick*='confirm']", count: 0
  end
  test "generation failures re-render the user's existing themes" do
    @user.user_themes.create!(name: "Saved Forest", variables: { "--surface-bg" => "#0f2d1f" })
    post collavre.user_themes_url, params: { description: " " }
    assert_response :success
    assert_includes response.body, "Saved Forest"
    assert_includes response.body, I18n.t("collavre.themes.alerts.description_empty")

    generator = Object.new
    generator.define_singleton_method(:generate) { |_description| {} }
    Collavre::AutoThemeGenerator.stub(:new, generator) do
      post collavre.user_themes_url, params: { description: "Unavailable" }
    end
    assert_response :success
    assert_includes response.body, "Saved Forest"
    assert_includes response.body, I18n.t("collavre.themes.alerts.generation_failed")
  end

  test "index shows an absolute share link without engine URL defaults" do
    host! "themes.example.test:8443"
    https!
    sign_in_as(@user, password: "password")
    theme = @user.user_themes.create!(name: "Forest", variables: { "--surface-bg" => "#0f2d1f" })
    import_path = collavre.import_user_themes_path(token: theme.share_token)

    Collavre::Engine.routes.stub(:default_url_options, {}) do
      get collavre.user_themes_path
    end

    assert_response :success
    assert_select "button[data-controller='copy-link'][data-copy-link-url-value=?]",
                  "https://themes.example.test:8443#{import_path}",
                  text: I18n.t("collavre.themes.share.copy_link")
  end

  test "shared link previews another user's theme" do
    theme = users(:two).user_themes.create!(name: "Ocean", variables: { "--surface-bg" => "#003366" })

    get collavre.import_user_themes_url(token: theme.share_token)

    assert_response :success
    assert_select ".shared-theme-name", text: "Ocean"
    assert_select "div[title='--surface-bg: #003366']"
    assert_select "input[name='apply'][value='1']"
  end

  test "importing a shared theme copies it into the current user's themes" do
    theme = users(:two).user_themes.create!(name: "Ocean", variables: { "--surface-bg" => "#003366" })

    assert_difference -> { @user.user_themes.count }, 1 do
      post collavre.import_user_themes_url(token: theme.share_token)
    end

    copy = @user.user_themes.order(:id).last
    assert_equal "Ocean", copy.name
    assert_equal({ "--surface-bg" => "#003366" }, copy.variables)
    assert_not_equal theme.id, copy.id
    assert_not_equal copy.id.to_s, @user.reload.theme
    assert_redirected_to collavre.user_themes_url
    assert_equal I18n.t("collavre.themes.share.imported"), flash[:notice]

    theme.destroy
    assert Collavre::UserTheme.exists?(copy.id)
  end

  test "importing with apply switches the current user to the copy" do
    theme = users(:two).user_themes.create!(name: "Ocean", variables: { "--surface-bg" => "#003366" })

    post collavre.import_user_themes_url(token: theme.share_token), params: { apply: 1 }

    copy = @user.user_themes.order(:id).last
    assert_equal copy.id.to_s, @user.reload.theme
    assert_equal I18n.t("collavre.themes.share.imported_and_applied"), flash[:notice]
  end

  test "importing with apply reports when applying the copy fails" do
    theme = users(:two).user_themes.create!(name: "Ocean", variables: { "--surface-bg" => "#003366" })
    @user.update_column(:email, "not-an-email")

    assert_difference -> { @user.user_themes.count }, 1 do
      post collavre.import_user_themes_url(token: theme.share_token), params: { apply: 1 }
    end

    assert_not_equal @user.user_themes.order(:id).last.id.to_s, @user.reload.theme
    assert_redirected_to collavre.user_themes_url
    assert_nil flash[:notice]
    assert_match I18n.t("collavre.themes.share.imported_but_apply_failed", errors: "").strip, flash[:alert]
  end

  test "shared preview and import drop unsafe CSS values" do
    theme = users(:two).user_themes.create!(name: "Evil", variables: {
      "--surface-bg" => "url(https://attacker.example/x.png)",
      "--text-primary" => "red;position:fixed",
      "--color-link" => "#3366ff"
    })

    get collavre.import_user_themes_url(token: theme.share_token)

    assert_response :success
    assert_no_match "attacker.example", response.body
    assert_no_match "position:fixed", response.body
    assert_select "div[title='--color-link: #3366ff']"

    post collavre.import_user_themes_url(token: theme.share_token)

    assert_equal({ "--color-link" => "#3366ff" }, @user.user_themes.order(:id).last.variables)
  end

  test "applied custom theme style renders only safe declarations" do
    theme = @user.user_themes.create!(name: "Mixed", variables: {
      "--surface-bg" => "#123456",
      "--text-input" => "#abcdef",
      "--color-link" => "url(https://attacker.example/x.png)"
    })
    @user.update!(theme: theme.id.to_s)

    get collavre.user_themes_url

    style = css_select("style#user-theme-styles").first.text
    assert_includes style, "--surface-bg: #123456 !important;"
    assert_includes style, "--color-input-text: #abcdef !important;"
    assert_not_includes style, "attacker.example"
  end

  test "shared themes without any safe values cannot be previewed or imported" do
    theme = users(:two).user_themes.create!(name: "Broken", variables: {
      "--surface-bg" => "url(https://attacker.example/x.png)",
      "--text-primary" => "red;position:fixed"
    })

    get collavre.import_user_themes_url(token: theme.share_token)
    assert_redirected_to collavre.user_themes_url
    assert_equal I18n.t("collavre.themes.share.no_safe_colors"), flash[:alert]

    assert_no_difference -> { Collavre::UserTheme.count } do
      post collavre.import_user_themes_url(token: theme.share_token), params: { apply: 1 }
    end
    assert_redirected_to collavre.user_themes_url
    assert_equal I18n.t("collavre.themes.share.no_safe_colors"), flash[:alert]
  end

  test "invalid share tokens are rejected" do
    theme = users(:two).user_themes.create!(name: "Ocean", variables: { "--surface-bg" => "#003366" })
    tokens = [ "bogus", theme.signed_id(purpose: :other) ]

    tokens.each do |token|
      get collavre.import_user_themes_url(token: token)
      assert_redirected_to collavre.user_themes_url
      assert_equal I18n.t("collavre.themes.share.invalid_link"), flash[:alert]

      assert_no_difference -> { Collavre::UserTheme.count } do
        post collavre.import_user_themes_url(token: token)
      end
      assert_redirected_to collavre.user_themes_url
    end

    token = theme.share_token
    theme.destroy
    get collavre.import_user_themes_url(token: token)
    assert_redirected_to collavre.user_themes_url
  end
end
