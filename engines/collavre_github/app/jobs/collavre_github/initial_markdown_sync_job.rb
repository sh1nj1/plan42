module CollavreGithub
  class InitialMarkdownSyncJob < ApplicationJob
    queue_as :default
    retry_on StandardError, wait: :polynomially_longer, attempts: 3

    limits_concurrency to: 1,
      key: ->(repository_link_id) { "link-#{repository_link_id}" },
      group: MarkdownSyncJob::CONCURRENCY_GROUP,
      duration: 15.minutes

    def perform(repository_link_id)
      link = CollavreGithub::RepositoryLink.find_by(id: repository_link_id)
      return unless link&.markdown_sync_enabled?

      user = link.creative.user
      return unless user

      Collavre::Creatives::History.track(actor: nil, origin: :sync) do
        CollavreGithub::MarkdownSync::InitialImportService.new(
          repository_link: link,
          user: user
        ).call
      end
    end
  end
end
