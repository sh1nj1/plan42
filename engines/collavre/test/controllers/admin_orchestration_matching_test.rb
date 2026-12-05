# frozen_string_literal: true

require "test_helper"

# Workflow rules always route, so the policy editor no longer exposes the
# `matching` policy type that carried the retired workflow_routing mode.
class AdminOrchestrationMatchingTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(users(:one), password: "password")
  end

  test "empty policy editor has no matching section" do
    get collavre.admin_orchestration_path

    assert_response :success
    policies = editor_policies
    refute policies.key?("matching")
    assert_equal %w[arbitration collaboration scheduling], policies.keys.sort
  end

  test "legacy matching policies are hidden and dropped when other policies are saved" do
    Collavre::OrchestratorPolicy.create!(policy_type: "matching", config: { "workflow_routing" => "off" })
    Collavre::OrchestratorPolicy.create!(policy_type: "scheduling", config: { "max_concurrent_jobs" => 5 })

    get collavre.admin_orchestration_path

    assert_response :success
    policies = editor_policies
    assert_equal({ "scheduling" => { "global" => { "max_concurrent_jobs" => 5 } } }, policies)
    policies["scheduling"]["global"]["max_concurrent_jobs"] = 3

    patch collavre.admin_orchestration_path, params: { policies_yaml: policies.to_yaml }

    assert_redirected_to collavre.admin_orchestration_path
    assert_empty Collavre::OrchestratorPolicy.for_type("matching")
    assert_equal 3, Collavre::OrchestratorPolicy.for_type("scheduling").global.sole.config["max_concurrent_jobs"]
  end

  %w[en ko].each do |locale|
    test "rejects matching policies as an unknown type in #{locale}" do
      users(:one).update!(locale: locale)
      existing = Collavre::OrchestratorPolicy.create!(policy_type: "scheduling", config: { "max_concurrent_jobs" => 5 })
      yaml = { "matching" => { "global" => { "workflow_routing" => "on" } } }.to_yaml

      assert_no_difference "Collavre::OrchestratorPolicy.count" do
        patch collavre.admin_orchestration_path(locale: locale), params: { policies_yaml: yaml }
      end

      assert_response :unprocessable_entity
      assert_equal({ "max_concurrent_jobs" => 5 }, existing.reload.config)
      assert_equal yaml, css_select("textarea[name='policies_yaml']").sole.text
      assert_equal I18n.t("admin.orchestration.unknown_policy_type", locale: locale, type: "matching"), flash[:alert]
    end
  end

  %w[arbitration scheduling collaboration].each do |type|
    test "continues to save User overrides for #{type}" do
      config = { "custom_options" => { "enabled" => true } }
      yaml = { type => { "overrides" => [ {
        "scope_type" => "User", "scope_id" => users(:ai_bot).id, "config" => config
      } ] } }.to_yaml

      patch collavre.admin_orchestration_path, params: { policies_yaml: yaml }

      assert_redirected_to collavre.admin_orchestration_path
      policy = Collavre::OrchestratorPolicy.sole
      assert_equal type, policy.policy_type
      assert_equal "User", policy.scope_type
      assert_equal users(:ai_bot).id, policy.scope_id
      assert_equal config, policy.config
    end
  end

  private

  def editor_policies
    YAML.safe_load(css_select("textarea[name='policies_yaml']").sole.text)
  end
end
