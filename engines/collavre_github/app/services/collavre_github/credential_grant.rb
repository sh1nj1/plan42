# frozen_string_literal: true

module CollavreGithub
  # Decides whose GitHub token a local git / gh process may borrow, and records
  # every decision in tool_usages.
  #
  # - A person calling with their own Collavre token gets their own GitHub
  #   account. GitHub decides what that account may touch.
  # - An AI agent never has a GitHub account of its own. It borrows the account
  #   of the sole human requester or, in their absence, its owner, only when:
  #     * it names that task (X-Collavre-Task) and the task is its own and active,
  #     * attribution is unambiguous and the owner explicitly allowed delegation
  #       on the repository link when the task has no human requester,
  #     * that person can write to the task's creative,
  #     * that person allowed AI agents to use their GitHub account,
  #     * the requested repository is linked (RepositoryLink) to the task's
  #       creative or one of its ancestors.
  # - Successful grants are rate limited per person and per task.
  class CredentialGrant
    TOOL_NAME = "github_git_credential"
    ACTIVE_TASK_STATUSES = %w[running delegated].freeze
    REPO_PATTERN = %r{\A[\w.-]+/[\w.-]+\z}
    HOURLY_LIMIT_PER_REQUESTER = 120
    HOURLY_LIMIT_PER_TASK = 60

    class Refused < StandardError
      STATUSES = {
        task_required: :forbidden, task_not_active: :forbidden, requester_unknown: :forbidden,
        requester_ambiguous: :forbidden, no_write_permission: :forbidden, agent_access_disabled: :forbidden,
        repo_required: :unprocessable_entity, repo_not_linked: :forbidden, owner_delegation_disabled: :forbidden,
        not_connected: :not_found, reconnect_required: :not_found, rate_limited: :too_many_requests,
        rotation_failed: :service_unavailable
      }.freeze

      attr_reader :code

      def initialize(code)
        @code = code
        super(I18n.t("collavre_github.credentials.errors.#{code}"))
      end

      def status
        STATUSES.fetch(code)
      end
    end

    def self.call(...)
      new(...).call
    end

    def initialize(user:, agent: nil, task_id: nil, repo: nil)
      @user = user
      @agent = agent
      @task_id = task_id.presence
      @repo = normalize_repo(repo)
      @usage_context = agent ? { agent: agent } : { requester: user }
    end

    # What the CLI receives. Read under the row lock that extended the lease,
    # so the token is the one the lease (and expires_at) belongs to.
    Lease = Data.define(:token, :login, :expires_at)

    # Returns a Lease.
    def call
      account = @agent ? grant_for_agent : grant_for_person
      lease = lend(account)
      audit(true)
      lease
    rescue Refused => e
      audit(false, e.code)
      raise
    end

    private

    # Everything that TokenRotation may change, or the owner may switch off,
    # since the checks above is checked again under the row lock.
    # The clock is read after the lock is acquired: waiting on a rotation
    # must not let a stale time slip past the MAX_LEASE_SPAN cap.
    def lend(account)
      result = account.with_lock do
        now = Time.current
        refuse!(:reconnect_required) if account.reconnect_required?
        refuse!(:agent_access_disabled) if @agent && !account.agent_access_enabled?
        ensure_owner_delegation!(account) if @delegated_owner_id
        next :revoked if account.lease_exhausted?(now) && renew_token(account, now) == :revoked

        account.extend_lease!(now)
        Lease.new(token: account.token, login: account.login, expires_at: account.token_leased_until)
      end
      # Raised outside the lock so the revoked mark is committed.
      refuse!(:reconnect_required) if result == :revoked
      result
    end

    def renew_token(account, now)
      TokenRotation.new(account, now).rotate!
    rescue Octokit::Error, Faraday::Error
      refuse!(:rotation_failed)
    end

    def grant_for_person
      account = connected_account(@user)
      refuse!(:rate_limited) if hourly_person_grants(@user) >= HOURLY_LIMIT_PER_REQUESTER
      account
    end

    def grant_for_agent
      task = active_task
      requester = credential_principal(task)
      @principal_digest = principal_digest(requester)
      refuse!(:no_write_permission) unless task.creative&.has_permission?(requester, :write)
      account = connected_account(requester)
      refuse!(:agent_access_disabled) unless account.agent_access_enabled?
      @repo_links = linked_repositories(task.creative)
      refuse!(:repo_not_linked) unless @repo_links.exists?
      ensure_within_limits!(task, requester)
      account
    end

    def active_task
      refuse!(:task_required) unless @task_id
      task = Collavre::Task.find_by(id: @task_id, agent_id: @agent.id, status: ACTIVE_TASK_STATUSES)
      refuse!(:task_not_active) unless task
      @usage_context = { task: task }
      task
    end

    def credential_principal(task)
      attribution = task.usage_attribution
      ids = Array(attribution["requester_ids"])
      channel_id = Collavre::User.where(email: Collavre::Channel::BOT_EMAIL).pick(:id)
      human_ids = ids - [ channel_id ].compact
      return delegated_owner if human_ids.empty?

      refuse!(:requester_ambiguous) unless human_ids.one?
      refuse!(:requester_unknown) if attribution["unknown_requester"]
      person = Collavre::User.find_by(id: human_ids.first)
      refuse!(:requester_unknown) unless person && !person.ai_user?

      person
    end

    def delegated_owner
      owner = @agent.creator
      refuse!(:requester_unknown) unless owner && !owner.ai_user?

      @delegated_owner_id = owner.id
      owner
    end

    # Keep request attribution as captured on the task while counting each lease
    # against the account holder, including when they were not the requester.
    def principal_digest(person)
      Digest::SHA256.hexdigest("github_credential_principal:#{person.id}")
    end

    def connected_account(person)
      account = CollavreGithub::Account.find_by(user_id: person.id)
      refuse!(:not_connected) if account&.token.blank?
      refuse!(:reconnect_required) if account.reconnect_required?
      account
    end

    def linked_repositories(creative)
      refuse!(:repo_required) unless @repo

      ancestor_ids = creative.effective_origin.self_and_ancestors.pluck(:id)
      CollavreGithub::RepositoryLink.where(creative_id: ancestor_ids)
                                    .where("LOWER(repository_full_name) = ?", @repo.downcase)
    end

    def ensure_owner_delegation!(account)
      return if @repo_links.exists?(github_account_id: account.id, owner_delegation_enabled: true)

      refuse!(:owner_delegation_disabled)
    end

    def ensure_within_limits!(task, requester)
      over = successful_grants.where(task_id: task.id).count >= HOURLY_LIMIT_PER_TASK ||
             hourly_person_grants(requester) >= HOURLY_LIMIT_PER_REQUESTER
      refuse!(:rate_limited) if over
    end

    def hourly_person_grants(person)
      grants = successful_grants
      grants.where(requester_id: person.id).or(grants.where(arguments_digest: principal_digest(person))).count
    end

    def successful_grants
      Collavre::ToolUsage.where(tool_name: TOOL_NAME, succeeded: true, occurred_at: 1.hour.ago..)
    end

    def refuse!(code)
      raise Refused, code
    end

    # "owner/repo", "owner/repo.git" and "/owner/repo.git" (git's credential
    # path) all name the same repository.
    def normalize_repo(repo)
      name = repo.to_s.strip.delete_prefix("/").delete_suffix("/").delete_suffix(".git")
      name if name.match?(REPO_PATTERN)
    end

    # tool_usages has no column for the repository, so the log line carries it.
    def audit(succeeded, refusal = nil)
      Collavre::ToolUsage::Recorder.new(context: @usage_context, source: "credential")
                                   .record(tool_name: TOOL_NAME, succeeded: succeeded, arguments_digest: @principal_digest)
      Rails.logger.info(
        "[CollavreGithub::CredentialGrant] user=#{@user.id} agent=#{@agent&.id.inspect} " \
        "task=#{@task_id.inspect} delegated_owner=#{@delegated_owner_id.inspect} repo=#{@repo.inspect} result=#{refusal || "granted"}"
      )
    end
  end
end
