# frozen_string_literal: true

module Collavre
  class AgentGatewaysController < ApplicationController
    before_action :set_gateway, only: %i[edit update destroy check registration_token revoke_tunnel]

    def index
      @agent_gateways = Current.user.owned_agent_gateways.order(:name)

      respond_to do |format|
        format.html
        # The list polls this to keep its connection beacons current.
        format.json { render json: @agent_gateways.map { |gateway| helpers.gateway_beacon_payload(gateway) } }
      end
    end

    def new
      @agent_gateway = Current.user.owned_agent_gateways.new
    end

    def create
      @agent_gateway = Current.user.owned_agent_gateways.new(gateway_params)
      if @agent_gateway.save
        return render_registration_token if @agent_gateway.reverse?

        redirect_to agent_gateways_path, notice: t("collavre.agent_gateways.created")
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      @has_stored_completion_key = @agent_gateway.completion_key.present?
    end

    def update
      attributes = gateway_params
      clear_completion_key = ActiveModel::Type::Boolean.new.cast(attributes.delete(:clear_completion_key))
      @has_stored_completion_key = @agent_gateway.completion_key.present?
      @clear_completion_key = clear_completion_key

      if clear_completion_key
        attributes[:completion_key] = nil
      elsif attributes[:completion_key].blank?
        attributes.delete(:completion_key)
      end

      %i[admin_key identity_secret].each do |key|
        attributes.delete(key) if attributes[key].blank?
      end

      if @agent_gateway.update(attributes)
        redirect_to agent_gateways_path, notice: t("collavre.agent_gateways.updated")
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      if @agent_gateway.destroy
        redirect_to agent_gateways_path, notice: t("collavre.agent_gateways.destroyed")
      else
        redirect_to agent_gateways_path, alert: t("collavre.agent_gateways.in_use")
      end
    end

    # Shown once: only the digest is stored. Issuing a new token voids the
    # previous unused one but leaves a registered proxy connected.
    def registration_token
      return redirect_to agent_gateways_path, alert: t("collavre.agent_gateways.tunnel.direct_only") unless @agent_gateway.reverse?

      render_registration_token
    end

    def revoke_tunnel
      @agent_gateway.revoke_tunnel_credential!
      redirect_to agent_gateways_path, notice: t("collavre.agent_gateways.tunnel.revoked")
    end

    def check
      if @agent_gateway.completion_key.present?
        data = connection_check_client(user_key: @agent_gateway.completion_key).engines
        render_connection_check(data, identity: "completion_key")
      else
        check_with_workspace_or_admin
      end
    rescue Collavre::CliProxy::Client::Error => e
      return retry_connection_check_with_workspace if e.code == "user_identity_required"

      render json: { ok: false, error: e.message, code: e.code }, status: :bad_gateway
    end

    private

    def set_gateway
      @agent_gateway = Current.user.owned_agent_gateways.find(params[:id])
    end

    def gateway_params
      params.require(:agent_gateway).permit(
        :name, :connection_mode, :base_url, :admin_key, :completion_key, :identity_secret,
        :tenant_id, :workspace_mode, :active, :clear_completion_key
      )
    end

    def render_registration_token
      @registration_token = @agent_gateway.issue_tunnel_registration_token!
      response.headers["Cache-Control"] = "no-store"
      respond_to do |format|
        # Turbo rejects a 200 HTML answer to a form post, and a redirect would
        # need the plaintext token to outlive this response.
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace_all(".gateway-settings", partial: "collavre/agent_gateways/registration_token")
        end
        format.html { render :registration_token }
      end
    end

    def retry_connection_check_with_workspace
      workspace = connection_check_workspace
      return render_identity_unverified unless workspace

      data = connection_check_client(workspace: workspace).engines
      render_connection_check(data, identity: "workspace")
    rescue Collavre::CliProxy::Client::Error => e
      render json: { ok: false, error: e.message, code: e.code }, status: :bad_gateway
    end

    def check_with_workspace_or_admin
      workspace = connection_check_workspace
      return retry_connection_check_with_workspace if workspace

      data = connection_check_client.engines
      render_identity_unverified(data)
    end

    def connection_check_workspace
      scope = @agent_gateway.agent_workspaces.order(:id)
      return scope.find_by(user: Current.user) if @agent_gateway.per_user?

      scope.joins(:agent).find_by(user_id: nil, users: { created_by_id: Current.user.id })
    end

    def connection_check_client(user_key: nil, workspace: nil)
      Collavre::CliProxy::Client.new(gateway: @agent_gateway, user_key: user_key, workspace: workspace)
    end

    def render_connection_check(data, identity:)
      render json: {
        ok: true,
        identity_verified: true,
        identity: identity,
        engines: Array(data["data"]).pluck("engine")
      }
    end

    def render_identity_unverified(data = {})
      render json: {
        ok: true,
        identity_verified: false,
        engines: Array(data["data"]).pluck("engine"),
        warning: t("collavre.agent_gateways.identity_unverified")
      }
    end
  end
end
