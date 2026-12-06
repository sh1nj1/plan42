# frozen_string_literal: true

require "sorbet-runtime"
require "rails_mcp_engine"

module CollavreGithub
  module Tools
    class PrMonitorService
      extend T::Sig
      extend ToolMeta
      include Concerns::PrRemoteState

      tool_name "pr_monitor"
      tool_description <<~DESC.strip
        Attach a GitHub PR monitor to a Collavre topic. Only open PRs can be
        attached: a PR that GitHub reports as merged or closed is rejected
        without creating a channel. After attachment,
        PR comments, reviews, merge conflicts, and failed CI checks are posted
        as topic messages. Every five minutes, verified repository links are
        checked for missed comments and reviews, merge conflicts, and failed
        CI checks. Returns a typed channel reference. Idempotent.
      DESC

      tool_param :topic_id, description: "The Collavre topic id to attach the PR channel to."
      tool_param :pr_url, description: "Full GitHub PR URL, e.g. https://github.com/owner/repo/pull/123"

      POLLING_NOTICE = "Webhooks are not registered for a localhost URL, so new PR comments " \
        "and reviews arrive through polling every 5 minutes."

      sig { params(topic_id: Integer, pr_url: String).returns(T::Hash[Symbol, T.untyped]) }
      def call(topic_id:, pr_url:)
        repo, pr_number = parse_pr_url(pr_url)

        topic = Collavre::Topic.find(topic_id)
        Collavre::Tools::TopicAuthorizer.authorize_feedback!(topic)
        rejection = not_open_rejection(topic, repo, pr_number)
        return rejection if rejection

        channel, attach_status = find_or_attach_channel(topic, repo, pr_number)
        # Re-seed announcement on fresh attach AND on detached->active so the
        # chip label/link cache is repopulated after the channel was previously
        # auto-detached (PR closed) and the user reattached it.
        if attach_status == :created || attach_status == :reactivated
          channel.inject_into_topic!(channel.attached_message)
        end

        result = {
          ok: true,
          channel_ref: "ch_#{channel.id}",
          topic: { id: topic.id, name: topic.name },
          creative: { id: topic.creative.id, title: topic.creative.creative_snippet },
          repo: repo,
          pr_number: pr_number
        }
        warning = ensure_webhook_events(topic, repo)
        result[:webhook_warning] = warning if warning
        result[:delivery_notice] = POLLING_NOTICE if CollavreGithub::WebhookEndpoint.loopback?(github_webhook_url)
        result
      end

      private

      # Monitoring a merged or closed PR is noise: no further reviews or CI
      # runs arrive, and the chip would claim the PR is open. Post-response
      # hooks fire on any PR URL an agent mentions, so this gate is what keeps
      # "PR #123 was merged" replies from re-attaching finished PRs. When no
      # verified account can read the PR, the state is unknown and attachment
      # proceeds as before.
      def not_open_rejection(topic, repo, pr_number)
        state = remote_pr_state(topic, repo, pr_number)
        return nil if state.nil? || state == "open"

        {
          ok: false,
          error: "#{repo}##{pr_number} is #{state.tr('_', ' ')}; only open PRs can be monitored.",
          repo: repo,
          pr_number: pr_number,
          pr_state: state
        }
      end

      # Wraps Collavre::ChannelAttacher with PR-specific create attrs and a
      # PR-specific reactivation reset (pr_state back to "open"). The shared
      # attacher handles the create/reactivate/noop lifecycle, including the
      # concurrent insert race and dismissed_at clearing — Mirror
      # WebhooksController#maybe_auto_attach_channel reactivation, so the
      # chip resurfaces under the not_dismissed render scope.
      sig { params(topic: Collavre::Topic, repo: String, pr_number: Integer).returns([ CollavreGithub::GithubPrChannel, Symbol ]) }
      def find_or_attach_channel(topic, repo, pr_number)
        Collavre::ChannelAttacher.call(
          channel_class: CollavreGithub::GithubPrChannel,
          lookup: -> { lookup_channel(topic, repo, pr_number) },
          create_attrs: {
            topic_id: topic.id,
            config: { "repo_full_name" => repo, "pr_number" => pr_number, "pr_state" => "open" }
          },
          on_reactivate: ->(channel) {
            channel.pr_state = "open" if channel.pr_state != "open"
          }
        )
      end

      # Make sure the repo's webhook subscribes to the PR-channel events
      # (issue_comment / pull_request_review / pull_request_review_comment).
      # Without these, GitHub never delivers comment payloads and the channel
      # silently misses them — exactly the bug that motivated this method.
      # Returns a warning string when provisioning cannot run or fails; nil on
      # success so the MCP response stays clean.
      def ensure_webhook_events(topic, repo)
        scoped_repository_ids(topic, repo).each do |repository_id|
          outcome = CollavreGithub::RepositoryProvisioningLock.with_lock(repository_id) do
            scoped_links = verified_scoped_repository_links_for(
              topic,
              repo,
              repository_id: repository_id
            )
            next :unverified if scoped_links.empty?

            all_failed = scoped_links.all? do |scoped_link|
              results = CollavreGithub::WebhookProvisioner.ensure_for_links(
                account: scoped_link.github_account,
                links: [ scoped_link ],
                webhook_url: github_webhook_url,
                force_hook_refresh: true
              )
              results.first&.last == :failed
            end
            if all_failed
              "webhook provisioning failed: GitHub API rejected the hook request (see logs)"
            end
          end
          next if outcome == :unverified

          # A nil outcome means a verified hook was refreshed successfully.
          # :shared is also success: the registered hook was patched before
          # WebhookProvisioner returned that status.
          return outcome
        end

        "no verified RepositoryLink found for #{repo} in topic creative scope; " \
          "webhook events not auto-provisioned"
      rescue => e
        Rails.logger.warn("[pr_monitor] webhook provisioning failed for #{repo}: #{e.class}: #{e.message}")
        "webhook provisioning failed: #{e.message}"
      end

      def scoped_repository_ids(topic, repo)
        candidate_ids = scoped_creative_ids(topic)
        return [] if candidate_ids.empty?

        CollavreGithub::RepositoryLink
          .where("LOWER(repository_full_name) = ?", repo.downcase)
          .where(creative_id: candidate_ids)
          .where.not(repository_id: nil)
          .distinct
          .pluck(:repository_id)
      end

      # Authorization and identity gate: a RepositoryLink for `repo` must live
      # in this topic's creative subtree, carry a stable repository id, and
      # resolve to that same id through its GitHub account. A stored name alone
      # is not safe provisioning evidence because GitHub can reuse a renamed
      # repository's old name.
      def verified_scoped_repository_links_for(topic, repo, repository_id:)
        candidate_ids = scoped_creative_ids(topic)
        return [] if candidate_ids.empty?

        candidates = CollavreGithub::RepositoryLink
          .where("LOWER(repository_full_name) = ?", repo.downcase)
          .where(creative_id: candidate_ids)
          .where(repository_id: repository_id)
          .order(:id)
          .to_a
        identities = {}

        candidates.uniq(&:github_account_id).select do |link|
          account = link.github_account
          next false if link.repository_id.blank? || account.nil?

          identity = identities.fetch(account.id) do
            identities[account.id] = CollavreGithub::Client.new(account).repository_identity(repo)
          rescue Octokit::Error, Faraday::Error => e
            Rails.logger.warn(
              "[pr_monitor] repository identity lookup failed for #{repo} through " \
              "account #{account.id}: #{e.class}: #{e.message}"
            )
            identities[account.id] = nil
          end
          identity&.id.to_s == link.repository_id.to_s
        end
      end

      def github_webhook_url
        CollavreGithub::WebhookEndpoint.url
      end
    end
  end
end
