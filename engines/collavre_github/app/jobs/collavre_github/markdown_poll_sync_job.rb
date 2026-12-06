module CollavreGithub
  # Polls one repository link's sync branch for Markdown changes.
  class MarkdownPollSyncJob < ApplicationJob
    queue_as :default

    # Shares a per-link concurrency group with the import and webhook sync jobs
    # so two writers never add the same file twice. A poll that finds another
    # sync running is dropped; the next sweep picks up whatever it missed.
    limits_concurrency to: 1,
      key: ->(repository_link_id) { "link-#{repository_link_id}" },
      group: MarkdownSyncJob::CONCURRENCY_GROUP,
      duration: 15.minutes,
      on_conflict: :discard

    def perform(repository_link_id)
      link = CollavreGithub::RepositoryLink.find_by(id: repository_link_id)
      return unless link&.markdown_sync_enabled?

      Collavre::Creatives::History.track(actor: nil, origin: :sync) do
        CollavreGithub::MarkdownSync::PollSyncService.new(repository_link: link).call
      end
    end
  end
end
