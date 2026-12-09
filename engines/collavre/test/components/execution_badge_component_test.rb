# frozen_string_literal: true

require "test_helper"

class ExecutionBadgeComponentTest < ViewComponent::TestCase
  Location = Struct.new(:label, :detail) do
    def present? = true
  end

  test "renders the label with the detailed location as its title" do
    render_inline(Collavre::ExecutionBadgeComponent.new(location: Location.new("Codex · Mac (macOS · arm64)", "Codex 0.61.0 · Mac (macOS 15 · arm64)")))

    assert_selector "span.comment-status-label.execution-location-label[title='Ran on: Codex 0.61.0 · Mac (macOS 15 · arm64)']",
                    text: "Codex · Mac (macOS · arm64)"
  end

  test "takes other classes and renders nothing without a location" do
    render_inline(Collavre::ExecutionBadgeComponent.new(location: Location.new("Codex", "Codex"), classes: "activity-execution-location"))
    assert_selector "span.activity-execution-location", text: "Codex"

    render_inline(Collavre::ExecutionBadgeComponent.new(location: nil))
    assert_no_selector "span"
  end
end
