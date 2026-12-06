# frozen_string_literal: true

require "test_helper"

class Comments::ActivityLogsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @user.update!(locale: :en)
    @creative = Collavre::Creative.create!(user: @user, description: "Timing")
    @task = Collavre::Task.create!(name: "Timed task", agent: @user, status: "done")
    @comment = Collavre::Comment.create!(user: @user, creative: @creative, task: @task, content: "Reply")
    started_at = Time.current - 100
    @task.task_actions.create!(action_type: "start", status: "done", created_at: started_at)
    @task.task_actions.create!(action_type: "completion", status: "done", created_at: started_at + 83)
    sign_in_as(@user, password: "password")
  end

  test "activity details display recorded run settings including local defaults" do
    @comment.activity_logs.create!(activity: "llm_query", log: {
      run_options: { reasoning_effort: nil, reasoning_source: "local_default", codex_fast_mode_configured: true }
    })
    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :en }
    assert_response :success
    assert_select ".activity-log-yaml", text: /reasoning_source: local_default/
    assert_select ".activity-log-yaml", text: /codex_fast_mode_configured: true/
  end

  test "does not add a standalone duration row without activity logs" do
    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :en }

    assert_response :success
    assert_select ".activity-log-duration, .activity-execution-time", count: 0
    assert_select ".activity-log-empty", text: "No activity logs available."
  end

  test "shows Korean time and preserves activity log details" do
    @user.update!(locale: :ko)
    @comment.activity_logs.create!(activity: "LLM", log: { response: "<script>alert(1)</script>" })
    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :ko }

    assert_response :success
    assert_select ".activity-log-duration", count: 0
    assert_select ".activity-time .activity-execution-time", text: "(1분 23초)"
    assert_select ".activity-name", text: "에이전트 활동"
    assert_select ".activity-time", text: /전\s*\(1분 23초\)/
    assert_select ".activity-log-yaml", text: /<script>alert\(1\)<\/script>/
    assert_select ".activity-log-yaml script", count: 0
  end

  test "does not show execution time for comments without a task" do
    @comment.update!(task: nil)
    @comment.activity_logs.create!(activity: "LLM")
    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :en }

    assert_response :success
    assert_select ".activity-log-duration, .activity-execution-time", count: 0
  end

  test "omits duration when completion evidence is missing" do
    @user.update!(locale: :ko)
    @comment.activity_logs.create!(activity: "LLM")
    @task.task_actions.where(action_type: "completion").delete_all
    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :ko }

    assert_response :success
    assert_select ".activity-log-duration, .activity-execution-time", count: 0
  end

  [ false, true ].each do |with_logs|
    test "shows latest review duration after finalization with logs=#{with_logs}" do
      original_task = @task
      review_task = Collavre::Task.create!(name: "Review", agent: @user, status: "running")
      review_task.task_actions.create!(action_type: "start", status: "done", created_at: 30.seconds.ago)
      review_task.task_actions.create!(action_type: "completion", status: "done", created_at: 10.seconds.ago)
      review = @creative.comments.create!(user: @user, content: "Revise", quoted_comment: @comment)
      placeholder = @creative.comments.create!(user: @user, content: "Working", task: review_task)
      placeholder.activity_logs.create!(user: @user, activity: "Review LLM") if with_logs

      Collavre::AiAgent::ResponseFinalizer.new(
        task: review_task, agent: @user, original_comment: review,
        reply_comment: placeholder, response_content: "Revised answer"
      ).finalize
      review_task.update!(status: "done")
      get creative_comment_activity_log_path(@creative, @comment), params: { locale: :en }

      assert_response :success
      assert_select ".activity-log-duration", count: 0
      assert_select ".activity-time .activity-execution-time", text: "(20s)", count: with_logs ? 1 : 0
      assert_select ".activity-name", text: "Agent activity", count: with_logs ? 1 : 0
      assert_equal 83, Collavre::TaskExecutionTime.seconds(original_task)
      assert_not Collavre::Comment.exists?(placeholder.id)
    end
  end

  test "shows task duration once beside the latest activity timestamp" do
    @comment.activity_logs.create!(activity: "Earlier LLM", log: { response: "Earlier response" }, created_at: 90.seconds.ago)
    @comment.activity_logs.create!(activity: "Latest LLM", log: { response: "Latest response" }, created_at: 20.seconds.ago)
    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :en }

    assert_response :success
    assert_select ".activity-execution-time", count: 1
    assert_select ".activity-log-item:first-child" do
      assert_select ".activity-name", text: "Agent activity"
      assert_select ".activity-log-yaml", text: /response: Latest response/
      assert_select ".activity-time", text: /ago\s*\(1m 23s\)/
      assert_select ".activity-execution-time[role='note'][title]", text: "(1m 23s)" do |elements|
        assert_equal "Execution time: 1m 23s", elements.first["aria-label"]
      end
    end
    assert_select ".activity-log-duration", count: 0
  end

  test "zero duration remains visible inside an activity timestamp" do
    @comment.activity_logs.create!(activity: "LLM")
    @task.task_actions.find_by!(action_type: "completion").update!(
      created_at: @task.task_actions.find_by!(action_type: "start").created_at
    )
    get creative_comment_activity_log_path(@creative, @comment)

    assert_response :success
    assert_select ".activity-time .activity-execution-time", text: "(0s)"
  end

  test "rejects users without creative read permission" do
    sign_in_as(users(:two), password: "password")
    get creative_comment_activity_log_path(@creative, @comment)

    assert_response :forbidden
  end

  test "hides activity logs of another user's private comment" do
    other = users(:two)
    Collavre::CreativeShare.create!(creative: @creative, user: other, permission: :read)
    @comment.update!(private: true)
    @comment.activity_logs.create!(activity: "llm_query", log: { messages: "secret" })
    sign_out
    sign_in_as(other, password: "password")

    get creative_comment_activity_log_path(@creative, @comment), params: { locale: :en }

    assert_response :not_found
  end

  test "rejects a comment requested through an unrelated creative" do
    other_creative = Collavre::Creative.create!(user: @user, description: "Elsewhere")

    get creative_comment_activity_log_path(other_creative, @comment), params: { locale: :en }

    assert_response :not_found
  end
end
