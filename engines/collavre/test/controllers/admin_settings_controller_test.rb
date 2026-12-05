require "test_helper"

class AdminSettingsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @user = users(:two)
  end

  test "should get index if admin" do
    sign_in_as(@admin, password: "password")
    get collavre.admin_settings_path
    assert_response :success
  end

  test "should return 404 if not admin" do
    sign_in_as(@user, password: "password")
    get collavre.admin_settings_path
    assert_response :not_found
  end

  test "should update settings" do
    sign_in_as(@admin, password: "password")
    patch collavre.admin_settings_path, params: { help_link: "https://new.example.com", auth_providers: [ "email" ] }
    assert_redirected_to collavre.admin_settings_path
    assert_equal "https://new.example.com", SystemSetting.help_menu_link
  end

  test "an administrator can configure screening" do
    sign_in_as(@admin, password: "password")
    patch collavre.admin_settings_path, params: { auth_providers: [ "email" ], screening_enabled: "1", screening_owner_turns: "1",
      screening_threshold: "0.4", screening_block_threshold: "0.8" }

    assert_redirected_to collavre.admin_settings_path
    assert SystemSetting.screening_enabled?
    assert SystemSetting.screening_owner_turns?
    assert_equal 0.4, SystemSetting.screening_threshold
    assert_equal 0.8, SystemSetting.screening_block_threshold

    patch collavre.admin_settings_path, params: { auth_providers: [ "email" ], screening_enabled: "0", screening_owner_turns: "0",
      screening_threshold: "0.5", screening_block_threshold: "0.9" }
    assert_redirected_to collavre.admin_settings_path
    refute SystemSetting.screening_enabled?
    refute SystemSetting.screening_owner_turns?
  end

  test "Typesafe settings are editable as integrations and used by the system screener" do
    sign_in_as(@admin, password: "password")
    key = "administrative-typesafe-secret"
    base = "https://judge.example.test"
    patch collavre.bulk_update_admin_integrations_path, params: { integration_setting: {
      typesafe_api_key: key, typesafe_api_base: base
    } }
    assert_redirected_to collavre.admin_integrations_path

    follow_redirect!
    assert_select "input[name='integration_setting[typesafe_api_key]'].masked-secret-field"
    assert_select "input[name='integration_setting[typesafe_api_base]'][placeholder='#{base}']"
    assert_not_includes response.body, key

    agent = users(:ai_bot)
    task = Collavre::Task.create!(name: "Screen", agent: agent, status: "running")
    client = Object.new
    def client.judge(*) = "judged"
    Collavre::AiClient.stub(:new, ->(**options) {
      assert_equal [ key, base ], options.values_at(:llm_api_key, :gateway_url)
      client
    }) do
      assert_equal "judged", Collavre::Screening::Screener.system(agent: agent, task: task).judge("text")
    end
  end

  test "an administrator can choose the screening error policy" do
    sign_in_as(@admin, password: "password")
    params = { auth_providers: [ "email" ], screening_enabled: "1", screening_threshold: "0.5", screening_block_threshold: "0.9" }
    patch collavre.admin_settings_path, params: params.merge(screening_error_policy: "pass")
    assert_redirected_to collavre.admin_settings_path
    assert_equal "pass", SystemSetting.screening_error_policy

    follow_redirect!
    assert_select "select[name='screening_error_policy'] option[selected][value='pass']"

    patch collavre.admin_settings_path, params: params.merge(screening_error_policy: "allow")
    assert_equal "pass", SystemSetting.screening_error_policy
    patch collavre.admin_settings_path, params: params
    assert_equal "pass", SystemSetting.screening_error_policy
  end

  test "invalid screening thresholds do not change settings" do
    sign_in_as(@admin, password: "password")
    patch collavre.admin_settings_path, params: { auth_providers: [ "email" ], screening_enabled: "1",
      screening_threshold: "0.8", screening_block_threshold: "0.3" }

    assert_response :unprocessable_entity
    refute SystemSetting.screening_enabled?
    assert_equal 0.5, SystemSetting.screening_threshold
  end

  test "an administrator can configure Jev routing thresholds" do
    sign_in_as(@admin, password: "password")
    get collavre.admin_settings_path
    assert_select "input[name='jev_routing_high_confidence'][value='0.9']"
    assert_select "input[name='jev_routing_low_confidence'][value='0.5']"
    assert_select "input[name='jev_routing_timeout_ms'][value='500']"
    assert_includes response.body, I18n.t("admin.settings.jev_routing_low_confidence_hint")

    patch collavre.admin_settings_path, params: { auth_providers: [ "email" ], jev_routing_high_confidence: "0.8",
      jev_routing_low_confidence: "0.8", jev_routing_timeout_ms: "1500" }

    assert_redirected_to collavre.admin_settings_path
    assert_equal I18n.t("admin.settings.updated"), flash[:notice]
    assert_equal 0.8, SystemSetting.jev_routing_high_confidence
    assert_equal 0.8, SystemSetting.jev_routing_low_confidence
    assert_equal 1500, SystemSetting.jev_routing_timeout_ms
  end

  test "Jev routing settings are left alone when the form omits them" do
    sign_in_as(@admin, password: "password")
    patch collavre.admin_settings_path, params: { auth_providers: [ "email" ] }

    assert_redirected_to collavre.admin_settings_path
    assert_nil SystemSetting.find_by(key: "jev_routing_high_confidence")
  end

  test "invalid Jev routing confidences do not change settings" do
    sign_in_as(@admin, password: "password")
    help_link = SystemSetting.help_menu_link
    [ [ "0.4", "0.6" ], [ "1.2", "0.5" ], [ "0.9", "0" ], [ "high", "0.5" ] ].each do |high, low|
      patch collavre.admin_settings_path, params: { auth_providers: [ "email" ], help_link: "https://changed.example.com",
        jev_routing_high_confidence: high, jev_routing_low_confidence: low, jev_routing_timeout_ms: "500" }

      assert_response :unprocessable_entity
      assert_includes response.body, I18n.t("admin.settings.jev_routing_invalid_confidences")
    end
    assert_equal help_link, SystemSetting.help_menu_link
    assert_nil SystemSetting.find_by(key: "jev_routing_high_confidence")
  end

  test "invalid Jev routing timeouts do not change settings" do
    sign_in_as(@admin, password: "password")
    [ "99", "10001", "1.5", "" ].each do |timeout|
      patch collavre.admin_settings_path, params: { auth_providers: [ "email" ], jev_routing_high_confidence: "0.9",
        jev_routing_low_confidence: "0.5", jev_routing_timeout_ms: timeout }

      assert_response :unprocessable_entity
      assert_includes response.body, I18n.t("admin.settings.jev_routing_invalid_timeout", min: 100, max: 10_000)
    end
    assert_nil SystemSetting.find_by(key: "jev_routing_timeout_ms")
  end

  test "password_min_length is clamped to floor of 8" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: { password_min_length: 1, auth_providers: [ "email" ] }

    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal SystemSetting::DEFAULT_PASSWORD_MIN_LENGTH, SystemSetting.password_min_length,
      "password_min_length should be clamped to floor of #{SystemSetting::DEFAULT_PASSWORD_MIN_LENGTH}"
  end

  test "password_min_length is clamped to ceiling of 72" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: { password_min_length: 100, auth_providers: [ "email" ] }

    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal 72, SystemSetting.password_min_length,
      "password_min_length should be clamped to ceiling of 72"
  end

  test "password_min_length accepts valid value within range" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: { password_min_length: 15, auth_providers: [ "email" ] }

    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal 15, SystemSetting.password_min_length
  end

  test "password_min_length form field has correct min attribute" do
    sign_in_as(@admin, password: "password")

    get collavre.admin_settings_path

    assert_response :success
    assert_select "input[name='password_min_length'][min='#{SystemSetting::DEFAULT_PASSWORD_MIN_LENGTH}'][max='72']"
  end

  test "ai_agent_turn_deadline_seconds persists and floors at 60" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: { ai_agent_turn_deadline_seconds: 900, auth_providers: [ "email" ] }
    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal 900, SystemSetting.ai_agent_turn_deadline_seconds

    patch collavre.admin_settings_path, params: { ai_agent_turn_deadline_seconds: 10, auth_providers: [ "email" ] }
    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal SystemSetting::DEFAULT_AI_AGENT_TURN_DEADLINE_SECONDS,
                 SystemSetting.ai_agent_turn_deadline_seconds,
                 "below-floor values fall back to the default"
  end

  test "creative history retention settings persist and enforce minimums" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: {
      creative_history_retention_count: 25,
      creative_history_retention_days: 45,
      auth_providers: [ "email" ]
    }
    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal 25, SystemSetting.creative_history_retention_count
    assert_equal 45, SystemSetting.creative_history_retention_days

    patch collavre.admin_settings_path, params: {
      creative_history_retention_count: 9,
      creative_history_retention_days: 6,
      auth_providers: [ "email" ]
    }
    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal SystemSetting::DEFAULT_CREATIVE_HISTORY_RETENTION_COUNT,
                 SystemSetting.creative_history_retention_count
    assert_equal SystemSetting::DEFAULT_CREATIVE_HISTORY_RETENTION_DAYS,
                 SystemSetting.creative_history_retention_days
  end

  test "creative history retention fields expose their minimums" do
    sign_in_as(@admin, password: "password")

    get collavre.admin_settings_path

    assert_response :success
    assert_select "input[name='creative_history_retention_count'][min='10'][value='50']"
    assert_select "input[name='creative_history_retention_days'][min='7'][value='90']"
  end

  test "update saves both home_page_path and home_page_path_authenticated" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: {
      home_page_path: "/creatives",
      home_page_path_authenticated: "/users",
      auth_providers: [ "email" ]
    }

    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    assert_equal "/creatives", SystemSetting.home_page_path
    assert_equal "/users", SystemSetting.home_page_path_authenticated
  end

  test "update clears home_page_path_authenticated when blank, falling back to default" do
    SystemSetting.find_or_create_by!(key: "home_page_path_authenticated") { |s| s.value = "/users" }
    Rails.cache.clear
    assert_equal "/users", SystemSetting.home_page_path_authenticated

    sign_in_as(@admin, password: "password")
    patch collavre.admin_settings_path, params: {
      home_page_path_authenticated: "",
      auth_providers: [ "email" ]
    }

    assert_redirected_to collavre.admin_settings_path
    Rails.cache.clear
    # Stored value is nil, but reader returns the default for authenticated users
    assert_nil SystemSetting.find_by(key: "home_page_path_authenticated")&.value
    assert_equal "/creatives", SystemSetting.home_page_path_authenticated
  end

  test "update rejects invalid home_page_path_authenticated" do
    sign_in_as(@admin, password: "password")

    patch collavre.admin_settings_path, params: {
      home_page_path_authenticated: "https://evil.example.com",
      auth_providers: [ "email" ]
    }

    assert_response :unprocessable_entity
  end

  test "index renders both home path fields" do
    sign_in_as(@admin, password: "password")

    get collavre.admin_settings_path

    assert_response :success
    assert_select "input[name='home_page_path']"
    assert_select "input[name='home_page_path_authenticated']"
  end
end
