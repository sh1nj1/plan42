module CollavreGithub
  # Enqueues a Markdown poll for every synced link without a registered
  # webhook. Links with a webhook keep receiving push events instead.
  class MarkdownPollSweepJob < ApplicationJob
    queue_as :default

    limits_concurrency to: 1,
      key: -> { "github-markdown-poll-sweep" },
      duration: 1.hour,
      on_conflict: :discard

    def perform
      RepositoryLink
        .where(markdown_sync_enabled: true, webhook_hook_id: nil)
        .where.not(markdown_root_creative_id: nil)
        .find_each { |link| MarkdownPollSyncJob.perform_later(link.id) }
    end
  end
end
