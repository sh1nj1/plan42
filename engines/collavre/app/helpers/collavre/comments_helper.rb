module Collavre
  module CommentsHelper
    def formatted_comment_action(comment)
      JSON.pretty_generate(JSON.parse(comment.action))
    rescue JSON::ParserError, TypeError
      comment.action.to_s
    end

    def comment_action_markdown(comment)
      parsed = JSON.parse(comment.action)
      parsed["markdown"] if parsed.is_a?(Hash) && parsed["markdown"].present?
    rescue JSON::ParserError, TypeError
      nil
    end

    # Run chip controls as same-size SVG glyphs: text glyphs (▶ ■ ⏸ ↻)
    # render at different sizes depending on the font.
    LOOP_RUN_CHIP_ICONS = {
      "pause" => '<rect x="4" y="3" width="3" height="10" rx="0.5"/><rect x="9" y="3" width="3" height="10" rx="0.5"/>',
      "resume" => '<path d="M4.5 2.8v10.4a.5.5 0 0 0 .77.42l8.1-5.2a.5.5 0 0 0 0-.84l-8.1-5.2a.5.5 0 0 0-.77.42z"/>',
      "restart" => '<path d="M8 3a5 5 0 1 0 4.9 6h-1.6A3.5 3.5 0 1 1 8 4.5c.97 0 1.84.4 2.47 1.03L8.5 7.5H13V3l-1.47 1.47A4.98 4.98 0 0 0 8 3z"/>',
      "stop" => '<rect x="3.5" y="3.5" width="9" height="9" rx="1"/>'
    }.freeze

    def loop_run_chip_icon(action)
      content_tag(:svg, LOOP_RUN_CHIP_ICONS.fetch(action).html_safe, # rubocop:disable Rails/OutputSafety
                  class: "loop-run-chip-icon", viewBox: "0 0 16 16", fill: "currentColor", "aria-hidden": "true")
    end

    # Client labels for the tree's ⚡ badge / loop indicator and the chat run
    # chip (see creative_tree_row_automation.js, loop_run_chip_controller.js).
    def automation_labels
      {
        badge: t("collavre.automation.badge_title"),
        states: t("collavre.automation.loop_states"),
        **t("collavre.automation.run_chip")
      }.to_json
    end
  end
end
