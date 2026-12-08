# frozen_string_literal: true

module Collavre
  class LocalAgentSetupsController < ApplicationController
    def show
      @gateways = Current.user.owned_agent_gateways.active.where(connection_mode: :reverse).order(:name)
      @connected_gateways = @gateways.select { |gateway| gateway.tunnel_connected? && gateway.chat_capable? }
      @agent_registered = OnboardingNotices.local_agent_created?(Current.user)
    end
  end
end
