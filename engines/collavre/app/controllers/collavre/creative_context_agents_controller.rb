# frozen_string_literal: true

module Collavre
  # Shares a creative with the rule agents its contexts name but that cannot
  # respond on it yet (see CreativesController#update_contexts' missing_agents).
  class CreativeContextAgentsController < ApplicationController
    def create
      creative = Creative.find(params[:id]).effective_origin(Set.new)
      unless creative.has_permission?(Current.user, :admin)
        render json: { error: t("collavre.creatives.errors.no_permission") }, status: :forbidden
        return
      end

      granted = Workflow::ContextAgentAccess.new(creative, Current.user).grant(params[:agent_ids])
      render json: { granted_ids: granted.map(&:id) }
    end
  end
end
