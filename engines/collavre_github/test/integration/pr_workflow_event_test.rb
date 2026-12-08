# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../../../collavre/test/support/workflow_creative_helper"

module CollavreGithub
  class PrWorkflowEventTest < ActionDispatch::IntegrationTest
    include WorkflowCreativeHelper

    setup do
      @workflow = create_rule_container
      @creative = create_workflow_creative(description: "Repository", data: { "context_ids" => [ @workflow.id ] })
      @link = RepositoryLink.create!(
        creative: @creative, github_account: create_github_account(users(:one)),
        repository_full_name: "owner/repo", repository_id: 123
      )
    end

    [
      [ "opened", false, "github_pr_opened" ],
      [ "closed", false, "github_pr_closed" ],
      [ "closed", true, "github_pr_merged" ]
    ].each do |action, merged, event|
      test "#{event} runs its matching rule once" do
        rule = create_workflow_rule(parent: @workflow, event: event, handler: { "type" => "none" })
        rule.update!(data: rule.data.deep_merge("workflow_rule" => {
          "when" => { "source" => [ "github_webhook" ], "liquid" => "pull_request.number == 42" }
        }))

        executions = Collavre::Workflow::Execution.where(rule_id: rule.id)
        assert_difference -> { executions.count }, 1 do
          2.times { deliver(action, merged: merged) }
        end

        execution = executions.sole
        assert_equal users(:one).id, execution.context.fetch("workspace_user_id")
        assert_equal event, execution.context["event_name"]
        assert_equal @creative.id, execution.chain.creative_id
        assert_equal "owner/repo", execution.context.dig("pull_request", "repository")
        assert_equal merged, execution.context.dig("pull_request", "merged")
      end
    end

    test "a repository account without current admin permission supplies no workspace principal" do
      @link.update!(github_account: create_github_account(users(:two)))
      rule = create_workflow_rule(parent: @workflow, event: "github_pr_opened", handler: { "type" => "none" })

      deliver("opened")

      execution = Collavre::Workflow::Execution.find_by!(rule_id: rule.id)
      assert_nil execution.context.fetch("workspace_user_id")
    end

    test "unrelated PR actions and unmatched rules do not run a workflow" do
      create_workflow_rule(parent: @workflow, event: "github_pr_merged", handler: { "type" => "none" })
      assert_no_difference -> { Collavre::Workflow::Execution.count } do
        deliver("synchronize")
        deliver("closed")
      end
    end

    private

    def deliver(action, merged: false)
      payload = {
        action: action, repository: { id: 123, full_name: "owner/repo" },
        pull_request: { number: 42, title: "Example", merged: merged, html_url: "https://github.com/owner/repo/pull/42" }
      }.to_json
      signature = OpenSSL::HMAC.hexdigest("SHA256", @link.webhook_secret, payload)
      post "/github/webhooks", params: payload, headers: {
        "Content-Type" => "application/json", "X-GitHub-Event" => "pull_request",
        "X-GitHub-Delivery" => "test-#{action}-#{merged}", "X-Hub-Signature-256" => "sha256=#{signature}"
      }
      assert_response :ok
    end
  end
end
