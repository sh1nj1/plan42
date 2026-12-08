# frozen_string_literal: true

require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class LocalAgentSetupsControllerTest < ActionDispatch::IntegrationTest
  include GatewayTunnelTestHelper

  setup do
    @owner = users(:two)
    @setup_path = collavre.local_agent_setup_path
    @firebase_path = collavre.admin_integrations_path(anchor: "integration-firebase")
  end

  test "setup requires a signed-in user" do
    get @setup_path
    assert_response :redirect
  end

  test "setup leads to reverse gateway creation and only lists the user's connected gateways" do
    sign_in_as(@owner, password: "password")
    get @setup_path
    assert_response :success
    assert_select "code", text: "npm install -g cli-openai-proxy"
    new_gateway_path = collavre.new_agent_gateway_path(connection_mode: "reverse")
    assert_select "a[href=?]", new_gateway_path
    assert_select "a[href=?]", @firebase_path, count: 0

    get new_gateway_path
    assert_select "input[name='agent_gateway[connection_mode]'][value='reverse'][checked]"

    gateway = create_reverse_gateway(owner: @owner)
    offline = create_reverse_gateway(owner: @owner, name: "Offline", connected: false)
    other = create_reverse_gateway(owner: users(:three))
    get @setup_path
    assert_select "a[href=?]", registration_path(gateway)
    assert_select "a[href=?]", registration_path(offline), count: 0
    assert_select "a[href=?]", registration_path(other), count: 0

    get registration_path(gateway)
    assert_select "select[name='llm_vendor'] option[value='cli_proxy'][selected]"
    assert_select "select[name='agent_gateway_id'] option[value=?][selected]", gateway.id.to_s

    get registration_path(other)
    assert_select "select[name='llm_vendor'] option[value='google'][selected]"
    assert_select "input[name='local_agent_setup']", count: 0
  end

  test "registering a local agent completes the onboarding card and returns to setup" do
    sign_in_as(@owner, password: "password")
    gateway = create_reverse_gateway(owner: @owner)
    post collavre.create_ai_users_path, params: {
      local_agent_setup: "1", agent_gateway_id: gateway.id, llm_vendor: "cli_proxy",
      name: "Local agent", ai_id: "local_setup_agent", llm_model: "codex/gpt-5.4",
      system_prompt: "Help with my tasks."
    }

    assert_redirected_to @setup_path
    assert_equal gateway, @owner.created_ai_users.find_by!(email: "local_setup_agent@ai.local").agent_gateway
    assert Collavre::UserNotice.find_by!(user: @owner, notice_key: "onboarding_local_agent").completed?

    Collavre::UserNotice.where(user: @owner, notice_key: "onboarding_local_agent").delete_all
    assert Collavre::NoticeRegistry.find(:onboarding_local_agent).done_for?(@owner)
    follow_redirect!
    assert_select "a[href=?]", registration_path(gateway), count: 0
  end

  test "system admins can open the Firebase settings from setup" do
    sign_in_as(users(:one), password: "password")
    get @setup_path
    assert_select "a[href=?]", @firebase_path

    get @firebase_path.split("#").first
    assert_select "#integration-firebase"
  end

  private

  def registration_path(gateway)
    collavre.new_ai_users_path(local_agent_setup: "1", agent_gateway_id: gateway.id)
  end
end
