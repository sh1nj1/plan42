# frozen_string_literal: true

module CollavreGithub
  module Tools
    module Concerns
      # Reads a PR's live state from GitHub through the accounts linked to the
      # topic's creative scope. Shared by pr_monitor (refuses to attach a PR
      # that is no longer open) and pr_state_set (resyncs a channel's state).
      module PrRemoteState
        extend ActiveSupport::Concern
        include PrChannelLocator

        private

        # @return [String, nil] "open", "merged", "closed_without_merge", or
        #   nil when no verified account could read the PR.
        def remote_pr_state(topic, repo, pr_number)
          verified_github_clients_for(topic, repo).each do |client|
            remote = remote_state(client, repo, pr_number)
            return remote if remote
          end
          nil
        end

        # GitHub reports merge and closure separately: `merged` is the
        # authoritative merge flag, and `state` only distinguishes open from
        # closed. Checking `merged` first is what keeps a squash-merged PR from
        # being recorded as closed_without_merge.
        def remote_state(client, repo, pr_number)
          pr = client.pull_request_details(repo, pr_number)
          return nil unless pr
          return "merged" if pr.merged

          pr.state.to_s == "closed" ? "closed_without_merge" : "open"
        end

        # A repository name is not an identity: GitHub can reuse it after a
        # rename. Keep only accounts whose live repository id matches a stable id
        # stored on an in-scope RepositoryLink, and reject the entire inherited
        # scope when another link claims the same name with a conflicting id.
        # Callers then try each verified account until one can read the PR.
        def verified_github_clients_for(topic, repo)
          candidate_ids = scoped_creative_ids(topic)
          return [] if candidate_ids.empty?

          links = CollavreGithub::RepositoryLink
            .where("LOWER(repository_full_name) = ?", repo.downcase)
            .where(creative_id: candidate_ids)
            .where.not(repository_id: nil)
            .order(:id)
            .to_a

          links.group_by(&:github_account_id).filter_map do |account_id, account_links|
            verified_client_for(account_id, account_links, topic, repo)
          end
        end

        def verified_client_for(account_id, links, topic, repo)
          client = CollavreGithub::Client.new(links.first.github_account)
          identity = client.repository_identity(repo)
          return nil if CollavreGithub::RepositoryLink.conflicting_repository_in_scope?(
            creative: topic.creative,
            full_name: repo,
            repository_id: identity.id
          )

          return client if links.any? { |link| link.repository_id.to_s == identity.id.to_s }

          nil
        rescue Octokit::Error, Faraday::Error => e
          Rails.logger.warn(
            "[#{self.class.name.demodulize}] repository identity lookup failed for #{repo} through " \
            "account #{account_id}: #{e.class}: #{e.message}"
          )

          nil
        end
      end
    end
  end
end
