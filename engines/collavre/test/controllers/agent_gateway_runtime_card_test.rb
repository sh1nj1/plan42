# frozen_string_literal: true

require "test_helper"
require_relative "../support/execution_location_test_helper"

class AgentGatewayRuntimeCardTest < ActionDispatch::IntegrationTest
  include ExecutionLocationTestHelper

  setup do
    @owner = users(:two)
    @owner.update!(locale: :en)
    @direct = create_direct_gateway(owner: @owner)
  end

  test "gateway settings show the reported execution environment" do
    sign_in_as(@owner, password: "password")
    get collavre.agent_gateways_path

    assert_response :success
    assert_select ".gateway-card .gateway-runtime", 1
    assert_select ".gateway-runtime" do
      assert_select "h3", "Execution environment"
      assert_select "dd", "macOS 15 · arm64"
      assert_select "dd", "Claude 2.1.3, Codex 0.61.0, Gemini (not detected)"
      assert_select "dd", "Xcode 16.2, Git 2.47.1"
      assert_select "dd .gateway-badge", 2
      assert_select "dd .gateway-badge", "ios-build"
      assert_select "dd", "1 / 4"
      assert_select "dd time[datetime=?]", @direct.runtime_reported_at.iso8601, text: "3 minutes ago"
    end
  end

  test "an old proxy without a report shows the empty state, and missing values say so" do
    reverse = create_reverse_gateway(owner: @owner, connected: false, name: "Office proxy")
    report_runtime(@direct, { "os" => { "family" => "other" }, "slots" => { "active" => 0 } })
    sign_in_as(@owner, password: "password")

    get collavre.agent_gateways_path
    assert_select "[aria-labelledby='#{ActionView::RecordIdentifier.dom_id(reverse, :runtime)}'] .gateway-runtime__empty",
                  /has not reported its execution environment/
    assert_select "[aria-labelledby='#{ActionView::RecordIdentifier.dom_id(@direct, :runtime)}']" do
      assert_select "dd", "Unknown"
      assert_select "dd", text: "None", count: 3
      assert_select "dd", "0 / Unknown"
    end
  end

  test "the edit page carries the same card in Korean" do
    @owner.update!(locale: :ko)
    sign_in_as(@owner, password: "password")

    get collavre.edit_agent_gateway_path(@direct)
    assert_response :success
    assert_select ".gateway-card.gateway-runtime h3", "실행 환경"
    assert_select ".gateway-runtime dd", "Claude 2.1.3, Codex 0.61.0, Gemini (감지되지 않음)"
  end

  test "the runtime card displays GPU models with optional VRAM" do
    report_runtime(@direct, {
      "gpus" => [ { "model" => "NVIDIA RTX 4090", "vramMiB" => 24_576 }, { "model" => "Apple M1 Max" } ]
    })

    sign_in_as(@owner, password: "password")
    get collavre.agent_gateways_path

    assert_response :success
    assert_select ".gateway-runtime dt", "GPU"
    assert_select ".gateway-runtime .gateway-badge", "NVIDIA RTX 4090 (24576 MiB VRAM)"
    assert_select ".gateway-runtime .gateway-badge", "Apple M1 Max"
  end

  test "the agent settings page names the gateway its calls run on" do
    agent = users(:ai_bot)
    agent.update!(created_by_id: @owner.id, llm_vendor: "cli_proxy", agent_gateway: @direct)
    sign_in_as(@owner, password: "password")

    get collavre.edit_ai_user_path(agent)
    assert_response :success
    assert_select ".gateway-runtime--profile h3", "Execution environment · Build Mac"
    assert_select ".gateway-runtime--profile dd", "macOS 15 · arm64"
  end

  test "a read-only viewer sees the card only when they can use the agent" do
    agent = users(:ai_bot)
    agent.update!(created_by_id: @owner.id, searchable: true, llm_vendor: "cli_proxy", agent_gateway: @direct)
    viewer = users(:three)
    sign_in_as(viewer, password: "password")

    get collavre.edit_ai_user_path(agent)
    assert_response :success
    assert_select ".gateway-runtime", count: 0

    Collavre::Contact.ensure(user: viewer, contact_user: agent)
    get collavre.edit_ai_user_path(agent)
    assert_select ".gateway-runtime--profile h3", "Execution environment · Build Mac"
  end
end
