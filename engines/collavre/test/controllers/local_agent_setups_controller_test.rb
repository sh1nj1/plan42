# frozen_string_literal: true

require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

# Walks the local agent onboarding cards through the pages and events that
# complete them: proxy connection, agent registration and, for system
# administrators, FCM.
class LocalAgentSetupsControllerTest < ActionDispatch::IntegrationTest
  include GatewayTunnelTestHelper

  BASICS = %i[onboarding_first_creative onboarding_sub_creative onboarding_call_agent].freeze

  setup do
    @owner = users(:two)
    BASICS.each { |key| Collavre::UserNotice.complete!(@owner, key) }
  end

  test "setup page requires a signed-in user" do
    get collavre.local_agent_setup_path
    assert_response :redirect
  end

  test "each local agent step is its own card that completes from its page" do
    sign_in_as(@owner, password: "password")
    Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
      card = current_card
      assert_equal "onboarding_connect_proxy", card[:key]

      get card[:cta_url]
      assert_select "#local-agent-setup-generate"
      assert_select "#local-agent-setup-prompt", count: 0
      post collavre.prompt_local_agent_setup_path
      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      gateway = @owner.owned_agent_gateways.sole
      assert gateway.reverse?
      assert gateway.tunnel_registration_pending?
      token = setup_prompt[/COLLAVRE_REGISTRATION_TOKEN=(\S+)/, 1]
      assert_includes setup_prompt, "npm install -g cli-openai-proxy"
      assert_includes setup_prompt, "COLLAVRE_URL=http://www.example.com"
      assert_includes setup_prompt, "LaunchAgent"
      assert_includes setup_prompt, "loginctl enable-linger"
      assert_includes setup_prompt, "TUNNEL_ALLOW_INSECURE=1"
      assert_equal setup_prompt, css_select("#local-agent-setup-copy").sole["data-copy-link-url-value"]
      assert_equal "pending", status(:onboarding_connect_proxy)

      Collavre::AgentGateway.register_tunnel(token, name: "laptop", version: "0.4.2")
      assert_equal "completed", status(:onboarding_connect_proxy)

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

  test "a new prompt reuses the unregistered gateway and voids the old token" do
    sign_in_as(@owner, password: "password")
    post collavre.prompt_local_agent_setup_path
    first_token = setup_prompt[/COLLAVRE_REGISTRATION_TOKEN=(\S+)/, 1]
    post collavre.prompt_local_agent_setup_path
    second_token = setup_prompt[/COLLAVRE_REGISTRATION_TOKEN=(\S+)/, 1]

    assert_equal 1, @owner.owned_agent_gateways.count
    refute_equal first_token, second_token
    assert_nil Collavre::AgentGateway.register_tunnel(first_token, name: "laptop", version: "0.4.2")
  end

  test "a registered gateway is never reused and the new one gets a free name" do
    sign_in_as(@owner, password: "password")
    Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
      create_reverse_gateway(owner: @owner, name: "My computer")
      create_reverse_gateway(owner: @owner, name: "My computer 2")
    end

    post collavre.prompt_local_agent_setup_path
    gateway = @owner.owned_agent_gateways.order(:id).last
    assert_equal "My computer 3", gateway.name
    assert gateway.tunnel_registration_pending?
  end

  test "a loopback Collavre does not allow an insecure tunnel" do
    host! "localhost"
    sign_in_as(@owner, password: "password")
    post collavre.prompt_local_agent_setup_path
    assert_includes setup_prompt, "COLLAVRE_URL=http://localhost"
    refute_includes setup_prompt, "TUNNEL_ALLOW_INSECURE"
  end

  test "agent form ignores gateways the user cannot use" do
    sign_in_as(@owner, password: "password")
    other = create_reverse_gateway(owner: users(:three))
    get collavre.new_ai_users_path(agent_gateway_id: other.id)
    assert_select "select[name='llm_vendor'] option[value='google'][selected]"
  end

  test "system admins get an FCM card that completes when Firebase is saved" do
    admin = users(:one)
    (BASICS + %i[onboarding_connect_proxy onboarding_register_agent])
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

  def setup_prompt
    css_select("#local-agent-setup-prompt").sole.text
  end

  def current_card(user = @owner)
    Collavre::Notices::Feed.new(user).items.find { |item| item[:kind] == "mission" }
  end

  def status(key, user = @owner)
    Collavre::UserNotice.find_by(user: user, notice_key: key.to_s)&.status
  end
end
