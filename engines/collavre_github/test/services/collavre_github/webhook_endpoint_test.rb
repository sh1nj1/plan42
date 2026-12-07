# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class WebhookEndpointTest < ActiveSupport::TestCase
    test "loopback? matches localhost and 127.0.0.1 regardless of case" do
      assert WebhookEndpoint.loopback?("http://localhost:3792/github/webhooks")
      assert WebhookEndpoint.loopback?("http://LocalHost/github/webhooks")
      assert WebhookEndpoint.loopback?("http://127.0.0.1:3000/github/webhooks")
      assert_not WebhookEndpoint.loopback?("https://collavre.example.com/github/webhooks")
    end

    test "loopback? treats unparsable or hostless URLs as not loopback" do
      assert_not WebhookEndpoint.loopback?("http://local host/github/webhooks")
      assert_not WebhookEndpoint.loopback?(nil)
    end

    test "url and loopback? default to this deployment's webhook URL" do
      assert_equal "http://example.com/github/webhooks", WebhookEndpoint.url
      assert_not WebhookEndpoint.loopback?

      Rails.application.config.action_mailer.stub(:default_url_options, { host: "localhost", port: 3792 }) do
        assert_equal "http://localhost:3792/github/webhooks", WebhookEndpoint.url
        assert WebhookEndpoint.loopback?
      end
    end
  end
end
