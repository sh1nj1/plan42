require "test_helper"

class Collavre::CommentsHelperTest < ActionView::TestCase
  include Collavre::CommentsHelper

  Stub = Struct.new(:action)

  test "automation_labels exposes the badge, loop state and run chip labels" do
    labels = I18n.with_locale(:ko) { JSON.parse(automation_labels) }

    assert_equal I18n.t("collavre.automation.badge_title.one", locale: :ko, count: 1),
                 labels.dig("badge", "one").sub("%{count}", "1")
    assert_equal "실행 중", labels.dig("states", "running")
    assert_equal "중지", labels["stop"]
  end

  test "loop_run_chip_icon renders every run chip control as a same-size svg" do
    Collavre::CommentsHelper::LOOP_RUN_CHIP_ICONS.each_key do |action|
      svg = Nokogiri::HTML5.fragment(loop_run_chip_icon(action)).at_css("svg.loop-run-chip-icon")

      assert svg, "#{action} has no icon"
      assert_equal "0 0 16 16", svg["viewbox"] || svg["viewBox"]
      assert_equal "true", svg["aria-hidden"]
      assert svg.element_children.any?, "#{action} icon is empty"
    end
    assert_equal %w[pause resume restart stop], Collavre::CommentsHelper::LOOP_RUN_CHIP_ICONS.keys
  end

  test "comment_action_markdown returns markdown string when key present" do
    comment = Stub.new({ markdown: "# Hello", raw: { a: 1 } }.to_json)
    assert_equal "# Hello", comment_action_markdown(comment)
  end

  test "comment_action_markdown returns nil when markdown key absent" do
    comment = Stub.new({ tool: "foo", result: "bar" }.to_json)
    assert_nil comment_action_markdown(comment)
  end

  test "comment_action_markdown returns nil when markdown value is blank" do
    comment = Stub.new({ markdown: "" }.to_json)
    assert_nil comment_action_markdown(comment)
  end

  test "comment_action_markdown returns nil for invalid JSON" do
    comment = Stub.new("not json {")
    assert_nil comment_action_markdown(comment)
  end

  test "comment_action_markdown returns nil for non-Hash JSON" do
    comment = Stub.new([ "markdown", "value" ].to_json)
    assert_nil comment_action_markdown(comment)
  end

  test "comment_action_markdown returns nil when action is nil" do
    comment = Stub.new(nil)
    assert_nil comment_action_markdown(comment)
  end
end
