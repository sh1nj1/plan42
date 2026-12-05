# frozen_string_literal: true

require "test_helper"

module CollavreGithub
  class CredentialGrantTest < ActiveSupport::TestCase
    setup do
      @owner = users(:one)
      @agent = users(:ai_bot)
      @account = CollavreGithub::Account.create!(user: @owner, github_uid: "1001", login: "owner-gh",
                                                 token: "gho_owner", agent_access_enabled: true)
      @project = creatives(:tshirt)
      @task_creative = Collavre::Creative.create!(user: @owner, description: "Task", parent: @project)
      CollavreGithub::RepositoryLink.create!(creative: @project, github_account: @account,
                                             repository_full_name: "Acme/App")
      @task = task_for(requester_ids: [ @owner.id ])
    end

    teardown do
      Collavre::Current.reset
    end

    test "an agent borrows its requester's account for a linked repository" do
      assert_equal @account, grant(repo: "acme/app")

      usage = Collavre::ToolUsage.last
      assert_equal [ CredentialGrant::TOOL_NAME, "credential", true ], [ usage.tool_name, usage.source, usage.succeeded ]
      assert_equal [ @task.id, @agent.id, @owner.id, "human" ], [ usage.task_id, usage.agent_id, usage.requester_id, usage.requester_kind ]
    end

    test "a grant leases the token" do
      freeze_time do
        grant
        assert_equal Time.current + Account::LEASE_DURATION, @account.reload.token_leased_until
      end
    end

    test "a token GitHub revoked is refused until the owner reconnects" do
      @account.update!(token_revoked_at: Time.current)

      assert_refused(:reconnect_required) { grant }
      assert_refused(:reconnect_required) { CredentialGrant.call(user: @owner) }
    end

    test "git's credential path forms name the same repository" do
      [ "/Acme/App.git", "acme/app.git/", "ACME/APP" ].each do |path|
        assert_equal @account, grant(repo: path)
      end
    end

    test "a person borrows their own account without a task or a linked repository" do
      @account.update!(agent_access_enabled: false)

      assert_equal @account, CredentialGrant.call(user: @owner, repo: "other/repo")
      usage = Collavre::ToolUsage.last
      assert_equal [ true, @owner.id, nil, nil ], [ usage.succeeded, usage.requester_id, usage.task_id, usage.agent_id ]
    end

    test "a person without a connected account is refused" do
      @account.update_columns(token: "")

      assert_refused(:not_connected) { CredentialGrant.call(user: @owner) }
    end

    test "an agent must name its task" do
      assert_refused(:task_required) { grant(task_id: nil) }

      usage = Collavre::ToolUsage.last
      assert_equal [ false, @agent.id, nil, "unknown" ], [ usage.succeeded, usage.agent_id, usage.task_id, usage.requester_kind ]
    end

    test "the task must be the agent's own active task" do
      other_agent = Collavre::User.create!(name: "Other bot", email: "other-bot@example.com", password: "password123",
                                           llm_vendor: "openai", llm_model: "gpt")
      foreign = task_for(requester_ids: [ @owner.id ], agent: other_agent)
      finished = task_for(requester_ids: [ @owner.id ], status: "done")

      assert_refused(:task_not_active) { grant(task_id: foreign.id) }
      assert_refused(:task_not_active) { grant(task_id: finished.id) }
      assert_refused(:task_not_active) { grant(task_id: "not-a-task") }
    end

    test "a delegated task counts as active" do
      delegated = task_for(requester_ids: [ @owner.id ], status: "delegated")

      assert_equal @account, grant(task_id: delegated.id)
    end

    test "the task needs exactly one known requester" do
      second = users(:two)

      assert_refused(:requester_unknown) { grant(task_id: task_for(requester_ids: []).id) }
      assert_refused(:requester_unknown) { grant(task_id: task_for(requester_ids: [ @owner.id ], unknown: true).id) }
      assert_refused(:requester_unknown) { grant(task_id: task_for(requester_ids: [ 0 ]).id) }
      assert_refused(:requester_ambiguous) { grant(task_id: task_for(requester_ids: [ @owner.id, second.id ]).id) }

      usage = Collavre::ToolUsage.last
      assert_equal [ false, "joint" ], [ usage.succeeded, usage.requester_kind ]
    end

    test "the requester must be able to write to the task's creative" do
      outsider = users(:two)
      CollavreGithub::Account.create!(user: outsider, github_uid: "2002", login: "outsider", token: "gho_x",
                                      agent_access_enabled: true)

      assert_refused(:no_write_permission) { grant(task_id: task_for(requester_ids: [ outsider.id ]).id) }
      assert_refused(:no_write_permission) { grant(task_id: task_for(requester_ids: [ @owner.id ], creative: nil).id) }
    end

    test "the requester must have a connected account that allows agents" do
      @account.update!(agent_access_enabled: false)
      assert_refused(:agent_access_disabled) { grant }

      @account.destroy!
      assert_refused(:not_connected) { grant }
    end

    test "the repository must be named and linked to the task's creative tree" do
      assert_refused(:repo_required) { grant(repo: nil) }
      assert_refused(:repo_required) { grant(repo: "not a repo") }
      assert_refused(:repo_not_linked) { grant(repo: "acme/other") }
    end

    test "grants are limited per task and per requester" do
      stub_const(CredentialGrant, :HOURLY_LIMIT_PER_TASK, 2) do
        2.times { grant }
        assert_refused(:rate_limited) { grant }

        other_task = task_for(requester_ids: [ @owner.id ])
        assert_equal @account, grant(task_id: other_task.id)
      end

      stub_const(CredentialGrant, :HOURLY_LIMIT_PER_REQUESTER, 3) do
        assert_refused(:rate_limited) { grant(task_id: task_for(requester_ids: [ @owner.id ]).id) }
        assert_refused(:rate_limited) { CredentialGrant.call(user: @owner) }
      end
    end

    test "only the last hour's successful grants count toward the limit" do
      stub_const(CredentialGrant, :HOURLY_LIMIT_PER_TASK, 1) do
        travel_to(2.hours.ago) { grant }
        assert_refused(:task_not_active) { grant(task_id: "missing") }

        assert_equal @account, grant
      end
    end

    test "refusals carry an HTTP status and a translated message" do
      CredentialGrant::Refused::STATUSES.each_key do |code|
        error = CredentialGrant::Refused.new(code)
        assert_equal I18n.t("collavre_github.credentials.errors.#{code}"), error.message
        assert_kind_of Symbol, error.status
      end
    end

    private

    def grant(task_id: @task.id, repo: "acme/app")
      CredentialGrant.call(user: @agent, agent: @agent, task_id: task_id, repo: repo)
    end

    def task_for(requester_ids:, unknown: false, status: "running", agent: @agent, creative: @task_creative)
      attribution = { "requester_ids" => requester_ids }
      attribution["unknown_requester"] = true if unknown
      # Task recomputes usage_attribution from its trigger on save.
      Collavre::Task.create!(agent: agent, creative: creative, name: "Work", status: status)
                    .tap { |task| task.update_column(:usage_attribution, attribution) }
    end

    def assert_refused(code)
      error = assert_raises(CredentialGrant::Refused) { yield }
      assert_equal code, error.code
    end

    def stub_const(klass, name, value)
      original = klass.const_get(name)
      klass.send(:remove_const, name)
      klass.const_set(name, value)
      yield
    ensure
      klass.send(:remove_const, name)
      klass.const_set(name, original)
    end
  end
end
