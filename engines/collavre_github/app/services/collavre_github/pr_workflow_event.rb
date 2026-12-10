# frozen_string_literal: true

module CollavreGithub
  module PrWorkflowEvent
    SOURCE = "github_webhook"

    def self.dispatch(event, payload, comment:, link:, delivery_guid:, creative_id: link.creative_id)
      return unless event == "pull_request" && comment

      pr = payload["pull_request"]
      return unless pr.is_a?(Hash) && pr["number"].present?

      name = case payload["action"]
      when "opened" then "github_pr_opened"
      when "closed" then pr["merged"] == true ? "github_pr_merged" : "github_pr_closed"
      end
      return unless name

      context = comment.dispatch_payload.except(:chat).merge(
        workspace_user_id: workspace_user_id(link, creative_id),
        pull_request: pr.slice("number", "title", "html_url", "merged").merge(
          "repository" => payload.dig("repository", "full_name")
        )
      )
      invocation = { source: SOURCE, job_id: "#{delivery_guid}:#{comment.creative_id}" } if delivery_guid.present?
      Collavre::SystemEvents::Dispatcher.dispatch_with_outcome(name, context, source: SOURCE, invocation: invocation)
    end

    # A PR monitored in a topic raises its event on that topic's creative too,
    # so rules linked there run (a PDD deck's sync rule), not only those
    # reaching the repository's creative.
    #
    # The event runs after the closing comment commits (its agent job must be
    # able to read the comment), so it cannot share the transaction that
    # detaches the channel. The channel instead carries the owed event until
    # the dispatch succeeds. A failure is raised once every channel had its
    # turn: the delivery then answers 5xx with its claim released, and a
    # redelivery finds the owed event on the detached channel.
    def self.dispatch_pending(event, payload, links:, delivery_guid:)
      return unless event == "pull_request" && payload["action"] == "closed"

      failure = nil
      repo = payload.dig("repository", "full_name").to_s.downcase
      channels = GithubPrChannel.where(pr_number: payload.dig("pull_request", "number"))
      channels.where("LOWER(repo_full_name) = ?", repo).find_each do |channel|
        comment = channel.pending_workflow_comment(delivery_guid)
        next unless comment

        dispatch_for_channel(event, payload, comment: comment, links: links, delivery_guid: delivery_guid)
        channel.workflow_event_dispatched!
      rescue => e
        Rails.logger.error("[CollavreGithub] channel #{channel.id} workflow event failed: #{e.class}: #{e.message}")
        failure ||= e
      end
      raise failure if failure
    end

    # +links+ are the repository's links; the event runs only while the
    # comment's creative is still in scope of one. The delivery id is keyed by
    # creative, so a channel on the repository's own creative does not run its
    # rule twice.
    def self.dispatch_for_channel(event, payload, comment:, links:, delivery_guid:)
      scope_ids = [ comment.creative_id ] + comment.creative.ancestors.pluck(:id)
      link = links.find { |candidate| scope_ids.include?(candidate.creative_id) }
      return unless link

      dispatch(event, payload, comment: comment, link: link, delivery_guid: delivery_guid, creative_id: comment.creative_id)
    end

    # The repository account's user speaks for the event only while admin of
    # the creative it runs on: the linked creative, or a monitored topic's.
    def self.workspace_user_id(link, creative_id)
      user = link.github_account.user
      return unless user && !user.ai_user?
      return unless Collavre::Creatives::PermissionChecker.current_allowed?(creative_id, user, :admin)

      user.id
    end
    private_class_method :workspace_user_id
  end
end
