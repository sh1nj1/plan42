# frozen_string_literal: true

module Collavre
  module Creatives
    # Measures tool-authored Markdown against the size of one Creative block.
    # A block is a title or one short piece of information: at most MAX_LINES
    # lines, and no image, table or code block besides its first line. Longer
    # content keeps its first line as the block's title and the rest is filed
    # under it as child Creatives (see Tools::CreativeBlockSplit).
    class BlockShape
      MAX_LINES = 5
      # One unbroken line this long reads as more than a block, and would
      # otherwise slip past the line count.
      MAX_CHARS = 500
      MAX_TITLE_CHARS = 100

      RULE_LINE = /\A([-*_])\s*\1\s*\1[\s\-*_]*\z/
      FENCE_LINE = /\A\s*(`{3,}|~{3,})/
      INDENTED_CODE_LINE = /\A(?: {4}| {0,3}\t)/
      MEDIA = /!\[[^\]]*\]\(|<img\b|<video\b/i
      SLIDE = /class=["'][^"']*\bppt-slide\b/
      HEADING_PREFIX = /\A\#{1,6}\s+/
      NOT_A_TITLE = /\A(?:[-*+]\s|\||`{3}|~{3}|!\[)/

      def initialize(markdown)
        @text = markdown.to_s.gsub(/\r\n?/, "\n")
      end

      def oversize?
        return false if whole?

        lines.size > MAX_LINES || @text.strip.length > MAX_CHARS || (lines.size > 1 && media?)
      end

      def title
        first_line.sub(HEADING_PREFIX, "").strip
      end

      def title_with_references
        [ title, reference_definitions.presence ].compact.join("\n\n")
      end

      def reference_definitions
        document_parts.last
      end

      def title_like?
        title.present? && title.length <= MAX_TITLE_CHARS && !first_line.match?(NOT_A_TITLE) &&
          !inline_crosses_title?
      end

      def body
        document_parts.first.lines.drop(title_line_index + 1).join
      end

      private

      def title_line_index
        document_parts.first.lines.index { |line| line.strip.present? && !line.strip.match?(RULE_LINE) } || 0
      end

      def inline_crosses_title?
        content = document_parts.join("\n\n")
        MarkdownImportBlocks.inline_crosses_line?(content, title_line_index + 1)
      end

      # Content that is one indivisible block whatever its length: a slide or
      # other raw HTML, a Ruby tool definition, one code block, one table.
      def whole?
        slide_or_html? || @text.include?("ToolMeta") || single_code_block? || single_table?
      end

      def slide_or_html?
        @text.match?(SLIDE) || first_line.start_with?("<")
      end

      def single_code_block?
        single_indented_code_block? || single_fenced_code_block?
      end

      def single_indented_code_block?
        @text.present? && @text.each_line.all? { |line| line.blank? || line.match?(INDENTED_CODE_LINE) }
      end

      def single_fenced_code_block?
        opening, *body = @text.lines.drop_while(&:blank?)
        marker = opening.to_s[/\A {0,3}(`{3,}(?=[^`\n]*\n?\z)|~{3,})/, 1]
        return false unless marker

        closing_fence = /\A {0,3}#{marker[0]}{#{marker.length},}[ \t]*\n?\z/
        closing_index = body.index { |line| line.match?(closing_fence) }
        # Without a closing fence, the code block runs to the end of the document.
        closing_index.nil? || body.drop(closing_index + 1).all?(&:blank?)
      end

      # Same recognition as the importer, so a table written without outer
      # pipes is kept whole too.
      def single_table?
        table_at?(0) && lines.all? { |line| MarkdownImporter.table_row?(line) }
      end

      def table_at?(index)
        MarkdownImporter.table_row?(lines[index]) && MarkdownImporter.alignment_row?(lines[index + 1])
      end

      def media?
        @text.match?(MEDIA) || fence_count >= 2 || lines.each_index.any? { |index| table_at?(index) }
      end

      def fence_count
        @fence_count ||= @text.lines.count { |line| line.match?(FENCE_LINE) }
      end

      def document_parts
        @document_parts ||= MarkdownReferences.extract(@text)
      end

      def first_line
        lines.first.to_s
      end

      def lines
        @lines ||= document_parts.first.lines.map(&:strip).reject { |line| line.empty? || line.match?(RULE_LINE) }
      end
    end
  end
end
