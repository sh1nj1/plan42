# frozen_string_literal: true

module CollavreGithub
  module PrWorkflowEvent
    SOURCE = "github_webhook"

    def self.dispatch(event, payload, comment:, delivery_guid:)
      return unless event == "pull_request" && comment

      pr = payload["pull_request"]
      return unless pr.is_a?(Hash) && pr["number"].present?

      name = case payload["action"]
      when "opened" then "github_pr_opened"
      when "closed" then pr["merged"] == true ? "github_pr_merged" : "github_pr_closed"
      end
      return unless name

      context = comment.dispatch_payload.except(:chat).merge(
        pull_request: pr.slice("number", "title", "html_url", "merged").merge(
          "repository" => payload.dig("repository", "full_name")
        )
      )
      invocation = { source: SOURCE, job_id: "#{delivery_guid}:#{comment.creative_id}" } if delivery_guid.present?
      Collavre::SystemEvents::Dispatcher.dispatch_with_outcome(name, context, source: SOURCE, invocation: invocation)
    end
  end
end
