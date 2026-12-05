# frozen_string_literal: true

module CollavreGithub
  module Api
    # Bearer (Doorkeeper) authenticated JSON API used by the collavre CLI.
    class BaseController < ActionController::API
      include Collavre::Api::Authenticatable

      before_action :authenticate!

      private

      def authenticate!
        return if find_user_by_bearer_token(extract_bearer_token)

        render json: { error: "unauthorized", message: I18n.t("collavre_github.credentials.errors.unauthorized") },
               status: :unauthorized
      end
    end
  end
end
