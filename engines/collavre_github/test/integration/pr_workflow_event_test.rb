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

    test "a merged PR monitored on a PDD deck topic runs the deck's sync rule" do
      users(:one).update!(locale: "en")
      Collavre::Current.user = users(:one)
      deck = create_workflow_creative(description: "Checkout deck", parent: @creative, data: { "kind" => "deck" })
      Collavre::Current.reset
      create_workflow_creative(description: "Problem", parent: deck)
      topic = deck.topics.create!(name: "Implementation", user: users(:one))
      GithubPrChannel.create!(topic: topic, config: { "repo_full_name" => "owner/repo", "pr_number" => 42 })
      sync = Collavre::Pdd::Template.find(users(:one)).children.find { |child| child.data["pdd_rule"] == "sync" }

      deliver("closed", merged: true)

      execution = Collavre::Workflow::Execution.find_by(rule_id: sync.id)
      assert execution, "the sync rule did not run"
      assert_equal deck.id, execution.chain.creative_id
      assert_equal 42, execution.context.dig("pull_request", "number")
      assert_equal users(:one).id, execution.context.fetch("workspace_user_id")
      assert_equal "merged", GithubPrChannel.find_by!(topic: topic).pr_state
    end

    test "a PR monitored on the repository's own creative runs its rule once" do
      rule = create_workflow_rule(parent: @workflow, event: "github_pr_merged", handler: { "type" => "none" })
      topic = @creative.topics.create!(name: "Implementation", user: users(:one))
      GithubPrChannel.create!(topic: topic, config: { "repo_full_name" => "owner/repo", "pr_number" => 42 })

      assert_difference -> { Collavre::Workflow::Execution.where(rule_id: rule.id).count }, 1 do
        deliver("closed", merged: true)
      end
    end

    test "a failed workflow dispatch on a monitored topic is retried by a redelivery" do
      deck_rules = create_rule_container
      deck = create_workflow_creative(description: "Deck", parent: @creative, data: { "context_ids" => [ deck_rules.id ] })
      rule = create_workflow_rule(parent: deck_rules, event: "github_pr_merged", handler: { "type" => "none" })
      topic = deck.topics.create!(name: "Implementation", user: users(:one))
      channel = GithubPrChannel.create!(topic: topic, config: { "repo_full_name" => "owner/repo", "pr_number" => 42 })
      executions = Collavre::Workflow::Execution.where(rule_id: rule.id)

      original = PrWorkflowEvent.method(:dispatch_for_channel)
      PrWorkflowEvent.define_singleton_method(:dispatch_for_channel) { |*, **| raise ActiveRecord::ConnectionFailed, "transient" }
      begin
        assert_raises(ActiveRecord::ConnectionFailed) { deliver("closed", merged: true) }
      ensure
        PrWorkflowEvent.define_singleton_method(:dispatch_for_channel, original)
      end

      assert channel.reload.detached?
      assert channel.pending_workflow_comment("test-closed-true")
      assert_nil channel.pending_workflow_comment("another-delivery")
      assert_empty executions

      assert_no_difference -> { topic.comments.count } do
        deliver("closed", merged: true)
      end

      assert_equal deck.id, executions.sole.chain.creative_id
      assert_nil channel.reload.pending_workflow_comment("test-closed-true")
      assert_no_difference -> { executions.count } do
        deliver("closed", merged: true)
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
