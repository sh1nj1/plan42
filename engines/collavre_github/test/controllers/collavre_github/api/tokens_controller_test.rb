# frozen_string_literal: true

require "test_helper"

module CollavreGithub
  module Api
    class TokensControllerTest < ActionDispatch::IntegrationTest
      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @app = Doorkeeper::Application.create!(
          name: "Test", redirect_uri: "urn:ietf:wg:oauth:2.0:oob",
          owner: @user, confidential: true, scopes: "public"
        )
        @account = CollavreGithub::Account.create!(
          user: @user, github_uid: "12345", login: "testuser", token: "gho_test_token_abc123",
          agent_access_enabled: true
        )
        @project = creatives(:tshirt)
        CollavreGithub::RepositoryLink.create!(creative: @project, github_account: @account,
                                               repository_full_name: "VReRV/plan42")
        @task = Collavre::Task.create!(agent: @agent, creative: @project, name: "Work", status: "running")
        @task.update_column(:usage_attribution, { "requester_ids" => [ @user.id ] })
      end

      test "returns 401 without a valid bearer token" do
        post "/github/api/token", params: { repo: "VReRV/plan42" }
        assert_response :unauthorized
        assert_equal "unauthorized", response.parsed_body["error"]

        post "/github/api/token", headers: { "Authorization" => "Bearer nope" }
        assert_response :unauthorized
      end

      test "lends a person their own token until the lease ends, uncached" do
        freeze_time do
          post "/github/api/token", params: { repo: "someone/else" }, headers: bearer(@user)

          assert_response :success
          assert_equal({ "token" => "gho_test_token_abc123", "login" => "testuser",
                         "expires_at" => (Time.current + Account::LEASE_DURATION).iso8601 },
                       response.parsed_body)
        end
        assert_includes response.headers["Cache-Control"], "no-store"
      end

      test "lends an agent its requester's token for the task it names" do
        post "/github/api/token", params: { repo: "vrerv/plan42.git" },
             headers: bearer(@agent).merge("X-Collavre-Task" => @task.id.to_s)

        assert_response :success
        assert_equal "gho_test_token_abc123", response.parsed_body["token"]
        assert_equal @task.id, Collavre::ToolUsage.last.task_id
      end

      test "a channel comment task uses owner delegation only while the link permits it" do
        @agent.update!(creator: @user)
        comment = Collavre::Comment.create!(creative: @project, user: Collavre::Channel.bot_user, content: "PR updated")
        task = Collavre::Task.create!(agent: @agent, creative: @project, name: "Channel event", status: "running",
                                     trigger_event_payload: { "comment" => { "id" => comment.id } })
        headers = bearer(@agent).merge("X-Collavre-Task" => task.id.to_s)
        link = @account.repository_links.sole

        post "/github/api/token", params: { repo: "VReRV/plan42" }, headers: headers
        assert_response :forbidden
        assert_equal "owner_delegation_disabled", response.parsed_body["error"]

        link.update!(owner_delegation_enabled: true)
        post "/github/api/token", params: { repo: "VReRV/plan42" }, headers: headers
        assert_response :success
        assert_equal "gho_test_token_abc123", response.parsed_body["token"]

        link.update!(owner_delegation_enabled: false)
        post "/github/api/token", params: { repo: "VReRV/plan42" }, headers: headers
        assert_response :forbidden
        assert_nil response.parsed_body["token"]
      end

      test "treats a workspace callback token as its agent" do
        gateway = Collavre::AgentGateway.create!(owner: @user, name: "Proxy", base_url: "https://proxy.example.com",
          admin_key: "admin", completion_key: "completion", identity_secret: "m" * 32, workspace_mode: :shared)
        agent = Collavre::User.create!(name: "Proxy Agent", email: "proxy-agent@ai.local", password: SecureRandom.hex(24),
          system_prompt: "Help", llm_vendor: "cli_proxy", llm_model: "paperclip/codex_local",
          created_by_id: @user.id, agent_gateway: gateway)
        workspace = Collavre::AgentWorkspace.resolve!(agent: agent, user: @user)

        post "/github/api/token", params: { repo: "VReRV/plan42" },
             headers: { "Authorization" => "Bearer #{workspace.callback_token}" }

        assert_response :forbidden
        assert_equal "task_required", response.parsed_body["error"]
      end

      test "maps a refusal to its status and translated message" do
        @account.update!(agent_access_enabled: false)

        post "/github/api/token", params: { repo: "VReRV/plan42" },
             headers: bearer(@agent).merge("X-Collavre-Task" => @task.id.to_s)

        assert_response :forbidden
        assert_equal "agent_access_disabled", response.parsed_body["error"]
        assert_equal I18n.t("collavre_github.credentials.errors.agent_access_disabled"), response.parsed_body["message"]
        assert_nil response.parsed_body["token"]
      end

      test "a person without a GitHub account gets 404" do
        @account.destroy!

        post "/github/api/token", headers: bearer(@user)

        assert_response :not_found
        assert_equal "not_connected", response.parsed_body["error"]
      end

      private

      def bearer(user)
        token = Doorkeeper::AccessToken.create!(application: @app, resource_owner_id: user.id,
                                                scopes: "public", expires_in: 1.hour)
        { "Authorization" => "Bearer #{token.token}" }
      end
    end
  end
end
