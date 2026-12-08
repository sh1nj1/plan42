# frozen_string_literal: true

module Collavre
  # Install guide for cli-openai-proxy. Installing happens on the user's own
  # computer, so the onboarding step completes when the user confirms it here
  # (or as soon as a proxy registers a reverse gateway).
  class LocalAgentSetupsController < ApplicationController
    def show; end

    def installed
      ActiveSupport::Notifications.instrument(OnboardingNotices::PROXY_INSTALLED, user: Current.user)
      redirect_to new_agent_gateway_path(connection_mode: "reverse")
    end
  end
end
