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
