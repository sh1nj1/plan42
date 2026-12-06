module CollavreGithub
  module MarkdownSync
    # Keeps Markdown sync current for links that receive no push webhooks
    # (e.g. a local install whose URL GitHub cannot reach).
    #
    # Instead of reading commits from a push payload, it compares the branch's
    # current tree with the blob SHAs stored on each synced creative and feeds
    # the difference to IncrementalSyncService as a synthetic push. Comparing
    # current state rather than commit ranges needs no cursor column and heals
    # itself after a missed poll or a force push.
    class PollSyncService
      def initialize(repository_link:)
        @link = repository_link
        @client = CollavreGithub::Client.new(repository_link.github_account)
      end

      # Returns true when changes were found and applied.
      def call
        return false unless @link.markdown_sync_enabled? && @link.markdown_root_creative

        branch = @link.markdown_sync_branch
        tree = @client.tree(@link.repository_full_name, branch)
        # Client#tree also returns [] when the fetch fails; treating that as an
        # empty branch would archive every synced file.
        return false if tree.empty?

        changes = diff(tree)
        return false if changes.values.all?(&:empty?)

        IncrementalSyncService.new(
          repository_link: @link,
          push_payload: { "ref" => "refs/heads/#{branch}", "commits" => [ changes ] },
          tree: tree
        ).call
        true
      end

      private

      def diff(tree)
        remote = markdown_blobs(tree)
        local = IncrementalSyncService.synced_creatives_for(@link)
          .select { |path, _| path.to_s.end_with?(".md") }
          .transform_values { |creative| creative.data.dig("source", "sha") }

        {
          "added" => (tracked_paths(remote) - local.keys),
          "modified" => local.keys.select { |path| remote.key?(path) && remote[path] != local[path] },
          "removed" => local.keys - remote.keys
        }
      end

      def markdown_blobs(tree)
        tree.each_with_object({}) do |entry, blobs|
          blobs[entry.path] = entry.sha if entry.type == "blob" && entry.path.end_with?(".md")
        end
      end

      # Mirrors the initial import's file cap so polling does not pull in the
      # files that import deliberately skipped.
      def tracked_paths(remote)
        remote.keys.first(InitialImportService::MAX_FILES)
      end
    end
  end
end
