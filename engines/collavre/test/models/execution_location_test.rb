# frozen_string_literal: true

require "test_helper"
require_relative "../support/execution_location_test_helper"

class ExecutionLocationTest < ActiveSupport::TestCase
  include ExecutionLocationTestHelper

  setup do
    @agent = users(:ai_bot)
    @task = Collavre::Task.create!(name: "Build", agent: @agent, status: "done")
    @direct = create_direct_gateway
  end

  test "known engines get product names and others show as reported" do
    assert_equal %w[Claude Codex Codex Gemini aider],
                 %w[claude codex codex_custom gemini aider].map { |engine| Collavre::ExecutionLocation.engine_name(engine) }
  end

  test "names the engine, the gateway and its platform for a direct gateway" do
    record_call(task: @task, gateway: @direct)

    location = @task.execution_location
    assert_equal "Codex · Build Mac (macOS · arm64)", location.label
    assert_equal "Codex 0.61.0 · Build Mac (macOS 15 · arm64)", location.detail
  end

  test "names a reverse tunnel gateway the same way" do
    reverse = create_reverse_gateway(connected: false, name: "Office proxy")
    report_runtime(reverse, MAC_RUNTIME.merge("os" => { "family" => "linux", "version" => "6", "arch" => "x64" }))
    record_call(task: @task, gateway: reverse, engine: "claude", version: "2.1.3")

    assert_equal "Claude · Office proxy (Linux · x64)", @task.execution_location.label
  end

  test "an unreported gateway shows its name, and an unknown engine version is left out" do
    record_call(task: @task, gateway: create_direct_gateway(name: "Old proxy", runtime: nil), engine: "claude", version: nil)

    location = @task.execution_location
    assert_equal "Claude · Old proxy", location.label
    assert_equal "Claude · Old proxy", location.detail
  end

  test "a call without an engine header shows only the gateway" do
    record_call(task: @task, gateway: @direct, engine: nil, version: nil)

    assert_equal "Build Mac (macOS · arm64)", @task.execution_location.label
  end

  test "a deleted gateway leaves the engine, and nothing when no engine was reported" do
    usage = record_call(task: @task, gateway: @direct)
    @direct.destroy!

    location = @task.reload.execution_location
    assert_equal [ "Codex", "Codex 0.61.0" ], [ location.label, location.detail ]
    usage.update_columns(runtime_engine: nil)
    assert_nil @task.reload.execution_location
  end

  test "non-gateway calls and other agents' calls do not locate the task" do
    record_call(task: @task, gateway: nil, engine: nil, version: nil)
    record_call(task: @task, gateway: @direct, agent: users(:one))

    assert_nil @task.execution_location
  end

  test "the latest call of the task wins" do
    reverse = create_reverse_gateway(connected: false, name: "Office proxy")
    record_call(task: @task, gateway: reverse, engine: "claude", at: 2.minutes.ago)
    record_call(task: @task, gateway: @direct, at: 1.minute.ago)

    assert_equal "Codex · Build Mac (macOS · arm64)", @task.execution_location.label
  end

  test "a comment shows the location only for its own agent's reply" do
    creative = Collavre::Creative.create!(user: users(:one), description: "Chat")
    record_call(task: @task, gateway: @direct)
    reply = Collavre::Comment.create!(creative: creative, user: @agent, task: @task, content: "Done")
    human = Collavre::Comment.create!(creative: creative, user: users(:one), task: @task, content: "Thanks")
    plain = Collavre::Comment.create!(creative: creative, user: @agent, content: "Hello")

    assert_equal "Codex · Build Mac (macOS · arm64)", Collavre::ExecutionLocation.for_reply(reply).label
    assert_nil Collavre::ExecutionLocation.for_reply(human)
    assert_nil Collavre::ExecutionLocation.for_reply(plain)
  end

  test "each activity log keeps the location of its own call" do
    creative = Collavre::Creative.create!(user: users(:one), description: "Chat")
    reply = Collavre::Comment.create!(creative: creative, user: @agent, task: @task, content: "Done")
    first = reply.activity_logs.create!(activity: "llm_query")
    retry_log = reply.activity_logs.create!(activity: "llm_query")
    reverse = create_reverse_gateway(connected: false, name: "Office proxy")
    record_call(task: @task, gateway: reverse, engine: "claude", activity_log_id: first.id)
    record_call(task: @task, gateway: @direct, activity_log_id: retry_log.id)

    assert_equal "Claude · Office proxy", first.execution_location.label
    assert_equal "Codex · Build Mac (macOS · arm64)", retry_log.execution_location.label
    assert_nil reply.activity_logs.create!(activity: "tool_execution").execution_location
  end

  test "the platform leaves out the OS version and an unreported arch" do
    assert_equal "macOS · arm64", @direct.runtime_platform
    report_runtime(@direct, { "os" => { "family" => "windows", "version" => "11", "arch" => "other" } })
    assert_equal "Windows", @direct.runtime_platform
    report_runtime(@direct, {})
    assert_nil @direct.runtime_platform
  end
end
