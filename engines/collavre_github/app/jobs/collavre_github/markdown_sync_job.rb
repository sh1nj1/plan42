module CollavreGithub
  class MarkdownSyncJob < ApplicationJob
    queue_as :default
    retry_on StandardError, wait: :polynomially_longer, attempts: 3

    # Every job that writes a link's synced Markdown tree runs in this group,
    # keyed by link, so concurrent writers cannot duplicate a file.
    CONCURRENCY_GROUP = "CollavreGithub::MarkdownSync".freeze

    limits_concurrency to: 1,
      key: ->(repository_link_id, *) { "link-#{repository_link_id}" },
      group: CONCURRENCY_GROUP,
      duration: 15.minutes

    def perform(repository_link_id, push_payload)
      link = CollavreGithub::RepositoryLink.find_by(id: repository_link_id)
      return unless link&.markdown_sync_enabled?

      Collavre::Creatives::History.track(actor: nil, origin: :sync) do
        CollavreGithub::MarkdownSync::IncrementalSyncService.new(
          repository_link: link,
          push_payload: push_payload
        ).call
      end
    end
  end
end
