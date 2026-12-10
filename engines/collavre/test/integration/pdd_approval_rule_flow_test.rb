# frozen_string_literal: true

require "test_helper"

# The whole path the slide view takes: PDD start, then the Approve toggle on
# each slide (an ordinary progress update) until the deck reaches 100%.
class PddApprovalRuleFlowTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @owner, @agent = users(:one), users(:ai_bot)
    @owner.update!(locale: "en")
    @agent.update!(endpoint_health_status: :online, endpoint_health_checked_at: Time.current)
    Collavre::User.where.not(llm_vendor: nil).update_all(routing_expression: nil)
    sign_in_as(@owner, password: "password")
    @deck = Collavre::Creative.create!(description: "Checkout redesign", user: @owner)
    perform_enqueued_jobs(only: Collavre::PermissionCacheJob) do
      Collavre::CreativeShare.create!(creative: @deck, user: @agent, shared_by: @owner, permission: :write)
    end
  end

  test "approving every slide of a started deck runs the template's approval rule" do
    post pdd_start_creative_path(@deck), as: :json
    assert_response :success
    slides = perform_enqueued_jobs(only: Collavre::PermissionCacheJob) do
      %w[Problem Solution].map { |title| Collavre::Creative.create!(description: title, user: @owner, parent: @deck) }
    end
    approval = Collavre::Pdd::Template.find(@owner).children.find { |child| child.data["pdd_rule"] == "approval" }

    perform_enqueued_jobs(only: Collavre::CreativeCompletedJob) do
      slides.each do |slide|
        patch "/creatives/#{slide.id}.json", params: { creative: { progress: "1" }, slide_approval: "1" }
        assert_response :success
      end
    end

    assert @deck.reload.completed?
    execution = Collavre::Workflow::Execution.find_by(rule_id: approval.id)
    assert execution, "the approval rule did not run"
    assert_equal @deck.id, execution.chain.creative_id
    assert_equal [ @agent.id ], execution.admissions.pluck(:agent_id), execution.reason
    message = Collavre::Comment.find(execution.context.dig("invocation", "comment", "id"))
    assert_equal @deck.main_topic, message.topic
    assert_includes message.content, "approval_request"
  end
end
