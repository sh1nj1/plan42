# frozen_string_literal: true

require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

# Walks the local agent onboarding cards through the pages and events that
# complete them: install, reverse gateway, agent registration and, for system
# administrators, FCM.
class LocalAgentSetupsControllerTest < ActionDispatch::IntegrationTest
  include GatewayTunnelTestHelper

  BASICS = %i[onboarding_first_creative onboarding_sub_creative onboarding_call_agent].freeze

  setup do
    @owner = users(:two)
    BASICS.each { |key| Collavre::UserNotice.complete!(@owner, key) }
  end

  test "install guide requires a signed-in user" do
    get collavre.local_agent_setup_path
    assert_response :redirect
  end

  test "each local agent step is its own card that completes from its page" do
    sign_in_as(@owner, password: "password")
    Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
      assert_equal "onboarding_install_proxy", current_card[:key]

      get collavre.local_agent_setup_path
      assert_select "#local-agent-install-command code", text: "npm install -g cli-openai-proxy"
      post collavre.installed_local_agent_setup_path
      assert_redirected_to collavre.new_agent_gateway_path(connection_mode: "reverse")
      assert_equal "completed", status(:onboarding_install_proxy)

      card = current_card
      assert_equal "onboarding_connect_gateway", card[:key]
      get card[:cta_url]
      assert_select "input#agent_gateway_connection_mode_reverse[checked]"
      gateway = create_reverse_gateway(owner: @owner)
      assert_equal "completed", status(:onboarding_connect_gateway)

      card = current_card
      assert_equal "onboarding_register_agent", card[:key]
      get card[:cta_url]
      assert_select "select[name='llm_vendor'] option[value='cli_proxy'][selected]"
      assert_select "select[name='agent_gateway_id'] option[value=?][selected]", gateway.id.to_s
      assert_select "#create-ai-agent-submit"

      post collavre.create_ai_users_path, params: {
        agent_gateway_id: gateway.id, llm_vendor: "cli_proxy", name: "Local agent",
        ai_id: "local_setup_agent", llm_model: "codex/gpt-5.4", system_prompt: "Help with my tasks."
      }
      assert_response :redirect
      assert_equal "completed", status(:onboarding_register_agent)
      assert_empty Collavre::Notices::Feed.new(@owner).items.select { |item| item[:kind] == "mission" }
    end
  end

  test "connecting a gateway first also finishes the install card" do
    Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
      create_reverse_gateway(owner: @owner)
    end

    assert_equal "completed", status(:onboarding_install_proxy)
    assert_equal "completed", status(:onboarding_connect_gateway)
    assert_equal "onboarding_register_agent", current_card[:key]
  end

  test "agent form ignores gateways the user cannot use" do
    sign_in_as(@owner, password: "password")
    other = create_reverse_gateway(owner: users(:three))
    get collavre.new_ai_users_path(agent_gateway_id: other.id)
    assert_select "select[name='llm_vendor'] option[value='google'][selected]"
  end

  test "system admins get an FCM card that completes when Firebase is saved" do
    admin = users(:one)
    (BASICS + %i[onboarding_install_proxy onboarding_connect_gateway onboarding_register_agent])
      .each { |key| Collavre::UserNotice.complete!(admin, key) }
    sign_in_as(admin, password: "password")

    Collavre::OnboardingNotices.stub(:fcm_configured?, false) do
      card = current_card(admin)
      assert_equal "onboarding_configure_fcm", card[:key]
      get card[:cta_url].split("#").first
      assert_select "#integration-firebase"
    end
    refute Collavre::NoticeRegistry.find(:onboarding_configure_fcm).visible_to?(@owner)

    Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
      patch collavre.bulk_update_admin_integrations_path, params: {
        integration_setting: { firebase_project_id: "demo-project", firebase_service_account_json: "{}" }
      }
    end
    assert_equal "completed", status(:onboarding_configure_fcm, admin)
  end

  test "saving Firebase completes the FCM card for every system admin" do
    admin = users(:one)
    other_admin = users(:three)
    other_admin.update!(system_admin: true)
    Collavre::UserNotice.seed!(other_admin, :onboarding_configure_fcm, :pending)
    sign_in_as(admin, password: "password")

    Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
      patch collavre.bulk_update_admin_integrations_path, params: {
        integration_setting: { firebase_project_id: "demo-project", firebase_service_account_json: "{}" }
      }
    end
    assert_equal "completed", status(:onboarding_configure_fcm, admin)
    assert_equal "completed", status(:onboarding_configure_fcm, other_admin)
    assert_nil status(:onboarding_configure_fcm, @owner)
  end

  private

  def current_card(user = @owner)
    Collavre::Notices::Feed.new(user).items.find { |item| item[:kind] == "mission" }
  end

  def status(key, user = @owner)
    Collavre::UserNotice.find_by(user: user, notice_key: key.to_s)&.status
  end
end
