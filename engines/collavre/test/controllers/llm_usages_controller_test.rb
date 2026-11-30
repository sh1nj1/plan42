require "test_helper"

class LlmUsagesControllerTest < ActionDispatch::IntegrationTest
  test "requires authentication" do
    get llm_usages_path
    assert_response :redirect
  end

  test "renders localized HTML and JSON without exposing raw logs" do
    sign_in_as(users(:two), password: "password")
    get llm_usages_path, params: { locale: "en" }
    assert_response :success
    assert_select "h1", I18n.t("collavre.llm_usages.title", locale: :en)
    assert_select "select[name=period] option", 3
    get llm_usages_path(format: :json)
    assert_response :success
    assert_equal "Asia/Seoul", response.parsed_body["timezone"]
    assert_equal [], response.parsed_body["rows"]
    get llm_usages_path, params: { period: "not-valid" }
    assert_response :unprocessable_entity
  end

  test "renders reported zero and unknown cells in both languages" do
    user = users(:two)
    sign_in_as(user, password: "password")
    Collavre::LlmUsage.create!(event_key: "view", execution_id: "view", owner_id: user.id,
      requester_kind: "unknown", vendor: "openai", model: "test", occurred_at: Time.current,
      input_tokens: 0, output_tokens: 2, raw_usage: { internal_marker: "usage-payload-should-not-render" })
    %w[en ko].each do |locale|
      user.update!(locale: locale)
      get llm_usages_path, params: { locale: locale, group: "owner" }
      assert_response :success
      assert_select "h1", I18n.t("collavre.llm_usages.title", locale: locale)
      assert_select "tbody tr", 1
      assert_select "td", text: user.name
      assert_select "td", text: "0"
      refute_includes response.body, "usage-payload-should-not-render"
    end
  end
  test "lists per-tool statistics in both languages and JSON" do
    user = users(:two)
    sign_in_as(user, password: "password")
    requester = users(:three)
    [ [ true, 10 ], [ false, 31 ] ].each_with_index do |(succeeded, duration), index|
      Collavre::ToolUsage.create!(event_key: "tool-#{index}", execution_id: "tools", source: "mcp", tool_name: "cron_list",
        succeeded: succeeded, duration_ms: duration, owner_id: user.id, requester_id: requester.id,
        requester_ids: [ requester.id ], requester_kind: "human", occurred_at: Time.current)
    end
    %w[en ko].each do |locale|
      user.update!(locale: locale)
      get llm_usages_path, params: { locale: locale }
      assert_response :success
      assert_select "#tool-usage-title", I18n.t("collavre.llm_usages.tools.title", locale: locale)
      assert_select ".usage-report__tools tbody tr", 1
      assert_select ".usage-report__tools td", text: "cron_list"
      assert_select ".usage-report__tools td", text: I18n.t("collavre.llm_usages.tools.milliseconds", value: "21", locale: locale)
      assert_select "select[name=requester_id] option", text: requester.name
    end
    get llm_usages_path(format: :json)
    assert_equal [ { "tool_name" => "cron_list", "calls" => 2, "failures" => 1, "average_duration_ms" => 21 } ],
      response.parsed_body["tools"]
    user.update!(locale: "en")
    get llm_usages_path, params: { locale: "en", requester_id: user.id }
    assert_select ".usage-report__tools p", text: I18n.t("collavre.llm_usages.tools.empty", locale: :en)
  end

  test "footer totals respect visibility dates and filters without duplicating executions" do
    user = users(:two)
    sign_in_as(user, password: "password")
    attributes = { execution_id: "shared", owner_id: user.id, requester_kind: "unknown",
                   vendor: "openai", model: "included", occurred_at: Time.zone.parse("2026-09-15 12:00:00") }
    Collavre::LlmUsage.create!(**attributes, event_key: "total-first", input_tokens: 1000,
      output_tokens: 0, cache_read_tokens: 10)
    Collavre::LlmUsage.create!(**attributes, event_key: "total-second", input_tokens: 2000,
      output_tokens: 0, occurred_at: attributes[:occurred_at] + 1.day)
    Collavre::LlmUsage.create!(**attributes, event_key: "total-hidden", owner_id: users(:one).id, input_tokens: 9000)
    Collavre::LlmUsage.create!(**attributes, event_key: "total-filtered", model: "excluded", input_tokens: 9000)
    Collavre::LlmUsage.create!(**attributes, event_key: "total-old", occurred_at: attributes[:occurred_at] - 1.year, input_tokens: 9000)

    %w[en ko].each do |locale|
      user.update!(locale: locale)
      get llm_usages_path, params: { locale: locale, from: "2026-09-01", to: "2026-09-30", model: "included" }
      assert_response :success
      assert_select "tbody tr", 2
      assert_select "table > tfoot:last-child tr", 1
      assert_select "tfoot th[scope=row][colspan='2']", I18n.t("collavre.llm_usages.total", locale: locale)
      assert_select "tfoot td" do |cells|
        assert_equal [ "2", "1", "3,000", "0" ], cells.first(4).map { |cell| cell.text.strip }
        assert_equal "10", cells[4].children.first.text.strip
        assert_includes cells[5].text, I18n.t("collavre.llm_usages.unknown", locale: locale)
      end
      assert_select "tfoot td:nth-child(6) small", I18n.t("collavre.llm_usages.missing", count: 1, locale: locale)
      assert_select "tfoot td:nth-child(7) small", I18n.t("collavre.llm_usages.missing", count: 2, locale: locale)
    end
  end

  test "empty reports keep the empty state without a footer" do
    sign_in_as(users(:two), password: "password")
    get llm_usages_path
    assert_response :success
    assert_select "tfoot", 0
    totals = Collavre::LlmUsage::Report.new(user: users(:two)).totals
    assert_equal 0, totals[:records]
    assert_equal 0, totals[:executions]
    Collavre::LlmUsage::TOKEN_FIELDS.each do |field|
      assert_nil totals[field]
      assert_equal 0, totals["#{field}_missing".to_sym]
    end
  end
  test "groups by task with omitted history counted once per task in both languages and JSON" do
    user = users(:two)
    sign_in_as(user, password: "password")
    named = Collavre::Task.create!(name: "Summarize topic", agent: users(:one))
    quiet = Collavre::Task.create!(name: "Short topic", agent: users(:one))
    unknown = Collavre::Task.create!(name: "No prompt log", agent: users(:one))
    named.task_actions.create!(action_type: "prompt_generated", payload: { messages: [], history_omitted: 3 })
    named.task_actions.create!(action_type: "prompt_generated", payload: { messages: [], history_omitted: 4 })
    named.task_actions.create!(action_type: "start", payload: { history_omitted: 100 })
    quiet.task_actions.create!(action_type: "prompt_generated", payload: { messages: [], history_omitted: 0 })
    unknown.task_actions.create!(action_type: "prompt_generated", payload: { messages: [] })
    day = Time.zone.parse("2026-09-15 12:00:00")
    [ [ named, day ], [ named, day + 1.day ], [ quiet, day ], [ unknown, day ] ].each_with_index do |(task, at), index|
      Collavre::LlmUsage.create!(event_key: "task-#{index}", execution_id: "task-#{index}", owner_id: user.id,
        task_id: task.id, requester_kind: "unknown", vendor: "openai", model: "test", occurred_at: at, input_tokens: 1)
    end
    range = { from: "2026-09-01", to: "2026-09-30" }

    %w[en ko].each do |locale|
      user.update!(locale: locale)
      get llm_usages_path, params: { locale: locale, group: "task", **range }
      assert_response :success
      assert_select "select[name=group] option[value=task]", I18n.t("collavre.llm_usages.task", locale: locale)
      assert_select "thead th", text: I18n.t("collavre.llm_usages.history_omitted", locale: locale)
      assert_select "tbody tr", 4
      assert_select "tbody td", text: "Summarize topic", count: 2
      assert_select "tbody td", text: "Short topic"
      assert_select "tbody tr td:last-child", text: "7", count: 2
      assert_select "tbody tr td:last-child", text: I18n.t("collavre.llm_usages.unknown", locale: locale)
      assert_select "tfoot td:last-child", "7"
    end

    get llm_usages_path(format: :json), params: { group: "task", **range }
    omitted = response.parsed_body["rows"].to_h { |row| [ [ row["period"], row["group"] ], row["history_omitted"] ] }
    assert_equal({ [ "2026-09-15", named.id ] => 7, [ "2026-09-16", named.id ] => 7,
                   [ "2026-09-15", quiet.id ] => 0, [ "2026-09-15", unknown.id ] => nil }, omitted)
    assert_equal 7, Collavre::LlmUsage::Report.new(user: user, params: { group: "task", **range }).totals[:history_omitted]
  end

  test "other groupings and task reports without logs leave the omitted column out or unknown" do
    user = users(:two)
    sign_in_as(user, password: "password")
    task = Collavre::Task.create!(name: "Session agent", agent: users(:one))
    Collavre::LlmUsage.create!(event_key: "plain", execution_id: "plain", owner_id: user.id, task_id: task.id,
      requester_kind: "unknown", vendor: "openai", model: "test", occurred_at: Time.current, input_tokens: 1)
    get llm_usages_path, params: { locale: "en", group: "agent" }
    assert_select "thead th", text: I18n.t("collavre.llm_usages.history_omitted", locale: :en), count: 0
    refute Collavre::LlmUsage::Report.new(user: user).totals.key?(:history_omitted)
    report = Collavre::LlmUsage::Report.new(user: user, params: { group: "task" })
    assert_nil report.totals[:history_omitted]
    assert_equal({}, Collavre::LlmUsage::HistoryOmission.by_task([]))
  end
  test "omitted history reads the JSON payload with the PostgreSQL operator there" do
    connection = Struct.new(:adapter_name).new("PostgreSQL")
    Collavre::TaskAction.stub(:connection, connection) do
      assert_equal "CAST(payload->>'history_omitted' AS INTEGER)", Collavre::LlmUsage::HistoryOmission.extract
    end
    assert_equal "CAST(json_extract(payload, '$.history_omitted') AS INTEGER)", Collavre::LlmUsage::HistoryOmission.extract
  end
end
