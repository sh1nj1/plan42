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

    test "FCM counts as configured with a project and either credential" do
      values = {}
      IntegrationSettings::Resolver.stub(:get, ->(key) { values[key] }) do
        refute OnboardingNotices.fcm_configured?
        values[:firebase_project_id] = "demo"
        refute OnboardingNotices.fcm_configured?
        values[:fcm_wif_service_account_email] = "push@demo.iam.gserviceaccount.com"
        assert OnboardingNotices.fcm_configured?
      end
    end

    test "an unregistered Firebase setting reads as missing" do
      IntegrationSettings::Registry.instance.stub(:find, nil) do
        assert_nil OnboardingNotices.fcm_setting(:firebase_project_id)
      end
    end
  end
end
