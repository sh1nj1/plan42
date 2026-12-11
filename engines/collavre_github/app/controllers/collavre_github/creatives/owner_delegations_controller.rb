# frozen_string_literal: true

module CollavreGithub
  module Creatives
    class OwnerDelegationsController < ApplicationController
      include Collavre::IntegrationSetup
      include Collavre::IntegrationPermission

      before_action :set_creative, :set_origin, :ensure_read_permission, :ensure_admin_permission

      def update
        enabled = params[:enabled]
        repository = params[:repository]
        unless repository.is_a?(String) && [ true, false ].include?(enabled)
          render json: {}, status: :unprocessable_entity
          return
        end

        account = Current.user.github_account
        unless account
          render json: {}, status: :not_found
          return
        end

        account.with_lock do
          link = account.repository_links.where(creative: @origin).lock.find_by!(repository_full_name: repository)
          link.update!(owner_delegation_enabled: enabled)
        end
        render json: { enabled: enabled }
      rescue ActiveRecord::RecordNotFound
        render json: {}, status: :not_found
      end

      private

      def integration_forbidden_message
        I18n.t("collavre_github.errors.forbidden")
      end
    end
  end
end
