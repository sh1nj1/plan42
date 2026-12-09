# frozen_string_literal: true

require "test_helper"
require_relative "../support/execution_location_test_helper"

class CommentsExecutionLocationTest < ActionDispatch::IntegrationTest
  include ExecutionLocationTestHelper

  setup do
    @user = users(:one)
    @user.update!(locale: :en, email_verified_at: Time.current)
    @agent = users(:ai_bot)
    @creative = Collavre::Creative.create!(user: @user, description: "Execution location")
    @direct = create_direct_gateway
    @reverse = create_reverse_gateway(connected: false, name: "Office proxy")
    report_runtime(@reverse, MAC_RUNTIME.merge("os" => { "family" => "linux", "version" => "6", "arch" => "x64" }))
    sign_in_as(@user, password: "password")
  end

  def agent_reply(gateway, engine:, content:)
    task = Collavre::Task.create!(name: content, agent: @agent, status: "done", creative: @creative)
    record_call(task: task, gateway: gateway, engine: engine)
    Collavre::Comment.create!(creative: @creative, user: @agent, task: task, content: content)
  end

  test "agent replies show where their call ran for direct and reverse tunnel gateways" do
    direct_reply = agent_reply(@direct, engine: "codex", content: "From the Mac")
    reverse_reply = agent_reply(@reverse, engine: "claude", content: "From the office")
    human = Collavre::Comment.create!(creative: @creative, user: @user, content: "Hi")

    get creative_comments_path(@creative)

    assert_response :success
    assert_select "##{dom_id(direct_reply)} .execution-location-label", text: "Codex · Build Mac (macOS · arm64)"
    assert_select "##{dom_id(reverse_reply)} .execution-location-label[title=?]",
                  "Ran on: Claude 0.61.0 · Office proxy (Linux 6 · x64)", text: "Claude · Office proxy (Linux · x64)"
    assert_select "##{dom_id(human)} .execution-location-label", count: 0
  end

  test "the comment list loads execution locations without a query per comment" do
    agent_reply(@direct, engine: "codex", content: "One")
    queries = count_location_queries { get creative_comments_path(@creative) }
    assert_equal 2, queries, "one query for the usages and one for their gateways"

    3.times { |index| agent_reply(@reverse, engine: "claude", content: "More #{index}") }
    assert_equal queries, count_location_queries { get creative_comments_path(@creative) }
    assert_select ".execution-location-label", count: 4
  end

  test "activity details show the location of each call" do
    reply = agent_reply(@direct, engine: "codex", content: "Retried")
    first = reply.activity_logs.create!(activity: "llm_query", created_at: 2.minutes.ago)
    retry_log = reply.activity_logs.create!(activity: "llm_query", created_at: 1.minute.ago)
    record_call(task: reply.task, gateway: @reverse, engine: "claude", activity_log_id: first.id)
    record_call(task: reply.task, gateway: @direct, engine: "codex", activity_log_id: retry_log.id)

    get creative_comment_activity_log_path(@creative, reply)

    assert_response :success
    assert_select ".activity-time .activity-execution-location", count: 2
    assert_select ".activity-log-item:nth-child(1) .activity-execution-location", text: "Codex · Build Mac (macOS · arm64)"
    assert_select ".activity-log-item:nth-child(2) .activity-execution-location", text: "Claude · Office proxy (Linux · x64)"
  end

  private

  def count_location_queries
    count = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      count += 1 if payload[:sql].match?(/FROM "(llm_usages|agent_gateways)"/)
    end
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end
