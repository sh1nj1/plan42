module CollavreGithub
  class Client
    MOCK_SERVER_DEFAULT = "http://localhost:4567"
    RepositoryIdentity = Data.define(:id, :full_name)
    TreeSnapshot = Data.define(:commit_sha, :entries, :truncated) do
      def complete?
        truncated == false && entries.is_a?(Array) && commit_sha.present?
      end
    end

    def initialize(account)
      options = { access_token: account.token }
      api_endpoint = resolve_api_endpoint
      options[:api_endpoint] = api_endpoint if api_endpoint.present?
      octokit = Octokit::Client.new(options)
      octokit.auto_paginate = true
      @client = TokenRefreshingClient.new(octokit, account)
    end

    def organizations
      client.organizations
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub organizations fetch failed: #{e.message}")
      []
    end

    def repositories_for_authenticated_user
      client.repos(nil, type: "all")
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub user repos fetch failed: #{e.message}")
      []
    end

    def repositories_for_organization(org)
      client.org_repos(org, type: "all")
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub org repos fetch failed: #{e.message}")
      []
    end

    def pull_request_details(repo_full_name, number)
      client.pull_request(repo_full_name, number)
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub PR fetch failed: #{e.message}")
      nil
    end

    def pull_request_discussion(repo_full_name, endpoint)
      client.paginate("repos/#{repo_full_name}/#{endpoint}").map { |item| item.to_h.deep_stringify_keys }
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub PR discussion fetch failed: #{e.class}")
      []
    end

    def pull_request_check_runs(repo_full_name, sha)
      client.check_runs_for_ref(repo_full_name, sha).check_runs
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub check runs fetch failed: #{e.class}")
      []
    end

    def pull_request_commit_statuses(repo_full_name, sha)
      client.paginate("repos/#{repo_full_name}/commits/#{sha}/status") do |data, response|
        data.statuses.concat(response.data.statuses)
      end.statuses
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub commit statuses fetch failed: #{e.class}")
      []
    end

    def pull_request_commit_messages(repo_full_name, number)
      client
        .pull_request_commits(repo_full_name, number)
        .map { |commit| commit.commit&.message }
        .compact
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub PR commits fetch failed: #{e.message}")
      []
    end

    def pull_request_diff(repo_full_name, number)
      files = client.pull_request_files(repo_full_name, number)
      formatted = files.filter_map do |file|
        next unless file.patch.present?

        <<~DIFF.strip
          diff --git a/#{file.filename} b/#{file.filename}
          #{file.patch}
        DIFF
      end
      formatted.join("\n\n").presence
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub PR files fetch failed: #{e.message}")
      nil
    end

    def repository_hooks(repo_full_name)
      client.hooks(repo_full_name)
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub hooks fetch failed for #{repo_full_name}: #{e.message}")
      []
    end

    # The same listing, with the failure reported instead of swallowed. A
    # caller asking whether a specific hook still exists cannot use the form
    # above: an empty array would mean "GitHub says it is gone" and "GitHub did
    # not answer" alike, and those two demand opposite actions.
    def repository_hooks!(repo_full_name)
      client.hooks(repo_full_name)
    end

    def repository_identity(repo_full_name)
      repository = client.repository(repo_full_name)
      RepositoryIdentity.new(id: repository.id, full_name: repository.full_name)
    end

    def create_repository_webhook(repo_full_name, url:, secret:, events:, content_type: "json")
      client.create_hook(
        repo_full_name,
        "web",
        {
          url: url,
          content_type: content_type,
          secret: secret
        },
        {
          events: events,
          active: true
        }
      )
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub create webhook failed for #{repo_full_name}: #{e.message}")
      nil
    end

    def update_repository_webhook(repo_full_name, hook_id, url:, secret:, events:, content_type: "json")
      client.edit_hook(
        repo_full_name,
        hook_id,
        "web",
        {
          url: url,
          content_type: content_type,
          secret: secret
        },
        {
          events: events,
          active: true
        }
      )
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub update webhook failed for #{repo_full_name}: #{e.message}")
      nil
    end

    def delete_repository_webhook(repo_full_name, hook_id)
      client.remove_hook(repo_full_name, hook_id)
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub delete webhook failed for #{repo_full_name}: #{e.message}")
      nil
    end

    # Fetch the default branch name for a repository
    def default_branch(repo_full_name)
      repo = client.repository(repo_full_name)
      repo.default_branch
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub default branch fetch failed: #{e.message}")
      "main"
    end

    # Keep the entry-only interface for import and webhook callers.
    def tree(repo_full_name, branch)
      tree_snapshot(repo_full_name, branch)&.entries || []
    end

    # Resolve the branch once so callers can reconcile and fetch from one commit.
    def tree_snapshot(repo_full_name, branch)
      sha = client.ref(repo_full_name, "heads/#{branch}").object.sha
      result = client.tree(repo_full_name, sha, recursive: true)
      TreeSnapshot.new(commit_sha: sha, entries: result[:tree], truncated: result[:truncated])
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub tree fetch failed: #{e.message}")
      nil
    end

    # Fetch file content (decoded) for a given path and ref
    def file_content(repo_full_name, path, ref: nil)
      opts = ref ? { ref: ref } : {}
      content = client.contents(repo_full_name, path: path, **opts)
      if content.encoding == "base64"
        Base64.decode64(content.content).force_encoding("UTF-8")
      else
        content.content
      end
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("GitHub file content fetch failed for #{path}: #{e.message}")
      nil
    end

    private

    attr_reader :client

    # Resolve the API endpoint via Resolver (DB > ENV), otherwise fall back to
    # the mock server in development when no real GitHub credentials are
    # configured.
    def resolve_api_endpoint
      endpoint =
        if defined?(Collavre::IntegrationSettings::Resolver)
          Collavre::IntegrationSettings::Resolver.get(:github_api_endpoint).presence
        else
          ENV["GITHUB_API_ENDPOINT"].presence
        end
      return endpoint if endpoint.present?

      github_client_id =
        if defined?(Collavre::IntegrationSettings::Resolver)
          Collavre::IntegrationSettings::Resolver.get(:github_client_id).presence
        else
          ENV["GITHUB_CLIENT_ID"].presence
        end

      if Rails.env.development? && github_client_id.blank?
        MOCK_SERVER_DEFAULT
      end
    end
  end
end
