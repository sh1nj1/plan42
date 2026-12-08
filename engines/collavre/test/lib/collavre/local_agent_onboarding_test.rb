# frozen_string_literal: true

require "test_helper"
require_relative "../../support/gateway_tunnel_test_helper"

module Collavre
  class LocalAgentOnboardingTest < ActiveSupport::TestCase
    include GatewayTunnelTestHelper

    setup { @routes = Collavre::Engine.routes.url_helpers }

    test "agent registration opens the form on the most recently connected gateway" do
      user = users(:two)
      assert_equal @routes.new_ai_users_path, OnboardingNotices.agent_registration_path(@routes, user)

      Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
        create_reverse_gateway(owner: user, name: "Old")
        create_reverse_gateway(owner: user, name: "Pending", connected: false)
        latest = create_reverse_gateway(owner: user, name: "Latest")
        latest.update_columns(tunnel_registered_at: 1.minute.from_now)
        assert_equal @routes.new_ai_users_path(agent_gateway_id: latest.id), OnboardingNotices.agent_registration_path(@routes, user)
      end
    end

    test "a revoked or disabled gateway does not count as connected" do
      user = users(:two)
      Turbo::StreamsChannel.stub(:broadcast_replace_to, nil) do
        gateway = create_reverse_gateway(owner: user)
        assert OnboardingNotices.gateway_connected?(user)

        gateway.revoke_tunnel_credential!
        refute OnboardingNotices.gateway_connected?(user)
        assert_equal @routes.new_ai_users_path, OnboardingNotices.agent_registration_path(@routes, user)

        connect_gateway(gateway)
        gateway.update!(active: false)
        refute OnboardingNotices.gateway_connected?(user)
        assert_equal @routes.new_ai_users_path, OnboardingNotices.agent_registration_path(@routes, user)
      end
    end

    test "FCM counts as configured with a project and a service account key" do
      with_fcm_settings(firebase_project_id: "demo") do |values|
        refute OnboardingNotices.fcm_configured?
        values[:firebase_service_account_json] = "{}"
        assert OnboardingNotices.fcm_configured?
        values[:firebase_project_id] = nil
        refute OnboardingNotices.fcm_configured?
      end
    end

    test "a WIF service account email alone does not configure FCM" do
      with_fcm_settings(firebase_project_id: "demo", fcm_wif_service_account_email: "push@demo.iam.gserviceaccount.com") do |values|
        refute OnboardingNotices.fcm_configured?
        values[:fcm_wif_audience] = "//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q"
        refute OnboardingNotices.fcm_configured?
        values[:fcm_wif_credential_source] = "{}"
        assert OnboardingNotices.fcm_configured?
      end
    end

    test "the Sender ID enables the default WIF only in production" do
      with_fcm_settings(firebase_project_id: "demo", fcm_sender_id: "123") do
        refute OnboardingNotices.fcm_configured?
        Rails.env.stub(:production?, true) { assert OnboardingNotices.fcm_configured? }
      end
    end

    test "an ADC path counts only when the file exists" do
      with_fcm_settings(firebase_project_id: "demo", google_application_credentials: "/nonexistent/adc.json") do |values|
        refute OnboardingNotices.fcm_configured?
        Tempfile.create("adc") do |file|
          values[:google_application_credentials] = file.path
          assert OnboardingNotices.fcm_configured?
        end
      end
    end

    test "an unregistered Firebase setting reads as missing" do
      IntegrationSettings::Registry.instance.stub(:find, nil) do
        with_credentials({}) { assert_nil OnboardingNotices.fcm_setting(:firebase_project_id) }
      end
    end

    test "Firebase configured in encrypted credentials counts as configured" do
      stored = { %i[firebase project_id] => "demo", %i[fcm service_account_json] => "{}" }
      with_fcm_settings({}, stored) do
        assert_equal "demo", OnboardingNotices.fcm_setting(:firebase_project_id)
        assert OnboardingNotices.fcm_configured?
      end
    end

    private

    def with_fcm_settings(initial = {}, credentials = {})
      values = initial.dup
      IntegrationSettings::Resolver.stub(:get, ->(key) { values[key] }) do
        with_credentials(credentials) { yield values }
      end
    end

    def with_credentials(stored)
      fake = Object.new
      fake.define_singleton_method(:dig) { |*path| stored[path] }
      Rails.application.stub(:credentials, fake) { yield }
    end
  end
end
