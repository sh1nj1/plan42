# frozen_string_literal: true

module Collavre
  module AiAgent
    # The message an approval prompt asks about. The earlier context is
    # already visible in the chat, so a prompt quotes one message, collapsed.
    # Escaped so the untrusted text cannot close the block or inject markup.
    module ApprovalExcerpt
      CHARS = 500

      def self.collapsed(text, summary:)
        quoted = ERB::Util.html_escape(text.to_s.truncate(CHARS)).gsub(/^/, "> ")
        "<details><summary>#{summary}</summary>\n\n#{quoted}\n\n</details>"
      end
    end
  end
end
