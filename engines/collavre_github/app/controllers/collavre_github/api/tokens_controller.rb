# frozen_string_literal: true

module CollavreGithub
  module Api
    # POST /github/api/token  { repo: "owner/repo" }
    #
    # Lends a GitHub token to the collavre CLI (git credential helper / gh
    # wrapper) so local git talks to GitHub directly. Who may borrow whose
    # account is decided by CredentialGrant. The token is meant for the CLI
    # only: agents must not call this endpoint and print the response.
    class TokensController < BaseController
      TASK_HEADER = "X-Collavre-Task"

      def create
        response.headers["Cache-Control"] = "no-store"
        account = CredentialGrant.call(
          user: current_user, agent: calling_agent,
          task_id: request.headers[TASK_HEADER], repo: params[:repo]
        )
        render json: { token: account.token, login: account.login, expires_at: account.token_leased_until&.iso8601 }
      rescue CredentialGrant::Refused => e
        render json: { error: e.code, message: e.message }, status: e.status
      end

      private

      # An agent calls either with its own token or with its workspace's
      # callback token (whose owner may be a person).
      def calling_agent
        token = Doorkeeper::AccessToken.by_token(extract_bearer_token)
        Collavre::AgentWorkspace.for_callback_access_token(token)&.agent ||
          (current_user if current_user.ai_user?)
      end
    end
  end
end
