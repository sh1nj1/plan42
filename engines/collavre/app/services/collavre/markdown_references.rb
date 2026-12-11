# frozen_string_literal: true

require "commonmarker"
require "set"

module Collavre
  module MarkdownReferences
    REFERENCE_DEFINITION = /^[ ]{0,3}\[(?:\\.|[^\]\\\n])+\]:[ \t]*(?:\n[ \t]*)?[^\s\n][^\n]*(?:\n[ \t]*(?:"[^"\n]*"|'[^'\n]*'|\([^\n]*\))[ \t]*(?=\n|\z))?/
    private_constant :REFERENCE_DEFINITION

    module_function

    # Definitions occupy gaps between the parser's top-level blocks.
    # Checking those gaps preserves definition-like text in prose and code.
    def extract(text)
      return [ text, "" ] unless text.match?(REFERENCE_DEFINITION)

      definitions = []
      blocks = markdown_block_lines(text)
      line = 1
      offset = 0
      content = text.gsub(REFERENCE_DEFINITION) do |candidate|
        start = Regexp.last_match.begin(0)
        line += text[offset...start].count("\n")
        offset = start
        next candidate if blocks.include?(line) || Commonmarker.parse("#{candidate}\n").first_child

        definitions << "#{candidate}\n"
        ""
      end
      [ content, definitions.join ]
    rescue Commonmarker::NestingDepthExceededError
      [ text, "" ]
    end

    def markdown_block_lines(text)
      Commonmarker.parse(text, options: { extension: { table: true } }).each_with_object(Set.new) do |node, lines|
        position = node.source_position
        lines.merge(position[:start_line]..position[:end_line])
      end
    end
    private_class_method :markdown_block_lines
  end
end
