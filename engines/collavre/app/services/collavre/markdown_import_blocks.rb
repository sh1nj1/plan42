module Collavre
  class MarkdownImportBlocks
    PRESERVED_DESCENDANT_TYPES = %i[code_block taskitem].freeze
    MULTILINE_INLINE_TYPES = %i[link image emph strong strikethrough code].freeze

    def self.find(content)
      parse(content).each_with_object({}) do |block, blocks|
        blocks[block.source_position[:start_line] - 1] = block if preserve_block?(block)
      end
    end

    def self.inline_crosses_line?(content, line)
      parse(content).walk.any? { |node| multiline_inline?(node, line: line) }
    rescue Commonmarker::NestingDepthExceededError
      true
    end

    def self.parse(content)
      Commonmarker.parse(content, options: { extension: { table: true, tasklist: true, strikethrough: true } })
    end
    private_class_method :parse

    def self.preserve_block?(block)
      return !block.fenced? if block.type == :code_block
      return true if block.type == :html_block

      block.walk.any? { |node| PRESERVED_DESCENDANT_TYPES.include?(node.type) || multiline_inline?(node) }
    end
    private_class_method :preserve_block?

    def self.multiline_inline?(node, line: nil)
      return false unless MULTILINE_INLINE_TYPES.include?(node.type)

      position = node.source_position
      line ||= position[:start_line]
      position[:start_line] <= line && line < position[:end_line]
    end
    private_class_method :multiline_inline?
  end
end
