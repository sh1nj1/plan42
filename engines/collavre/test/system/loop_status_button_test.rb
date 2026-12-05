# frozen_string_literal: true

require_relative "../application_system_test_case"

class LoopStatusButtonTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(
      email: "trigger-test@example.com",
      password: SystemHelpers::PASSWORD,
      name: "TriggerUser",
      email_verified_at: Time.current,
      notifications_enabled: false
    )

    @parent = Collavre::Creative.create!(user: @user, description: "Stage")
    @task = Collavre::Creative.create!(user: @user, parent: @parent, description: "Looping task")
    Collavre::LoopRun.create!(topic: @task.main_topic, creative: @task, config: Collavre::TriggerLoopConfig.build(
      @task.main_topic.id, source: "keep", state: "paused", current_iteration: 2, max_iterations: 5
    ))

    sign_in_via_ui(@user)
  end

  test "the popup shows the creative loop with its control hint" do
    visit collavre.creatives_path(id: @task.id, open_comments: true)

    assert_selector "#comments-popup", wait: 10
    assert_selector "[data-comments--loop-status-target='button'][title='Paused (2/5) — click to resume']", wait: 10
  end
end
