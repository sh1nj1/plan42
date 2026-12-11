# frozen_string_literal: true

require "test_helper"

module Collavre
  module Creatives
    class BlockShapeTest < ActiveSupport::TestCase
      def shape(text) = BlockShape.new(text)

      test "a title or a short note is one block" do
        assert_not shape("Just a title").oversize?
        assert_not shape("Title\n\nline 2\nline 3\nline 4\nline 5").oversize?
        assert_not shape(nil).oversize?
      end

      test "more than five lines is oversize; blank lines and rules do not count" do
        assert shape("Title\na\nb\nc\nd\ne").oversize?
        assert_not shape("Title\n\n---\n\na\n\n***\nb\nc\nd").oversize?
      end

      test "one unbroken long line is oversize" do
        assert shape("x" * 501).oversize?
        assert_not shape("x" * 500).oversize?
      end

      test "an image, table or code block besides the first line is oversize" do
        assert shape("Title\n![shot](https://example.com/a.png)").oversize?
        assert shape("Title\n<img src=\"/a.png\">").oversize?
        assert shape("Title\n| a | b |\n| --- | --- |\n| 1 | 2 |").oversize?
        assert shape("Title\n```\ncode\n```").oversize?
        assert_not shape("![shot](https://example.com/a.png)").oversize?
      end

      test "one code block, one table, raw HTML and a tool definition are stored whole" do
        code = "```ruby\n#{(1..20).map { |i| "line #{i}" }.join("\n")}\n```"
        table = "| a | b |\n| --- | --- |\n#{(1..10).map { |i| "| #{i} | x |" }.join("\n")}"
        slide = "<div class=\"ppt-slide\">\n#{"<p>row</p>\n" * 10}</div>"
        html = "<details>\n#{"<p>row</p>\n" * 10}</details>"
        tool = "My tool\n\n```ruby\nclass T\n  extend ToolMeta\n  tool_name \"t\"\n  def call; end\nend\n```"
        nested_slide = "Intro\n<div class='deck ppt-slide'>\n#{"<p>row</p>\n" * 10}</div>"

        [ code, table, slide, html, tool, nested_slide ].each do |text|
          assert_not shape(text).oversize?, text
        end
        assert shape("#{code}\n\nand a trailing remark").oversize?
      end

      test "backticks in an info string invalidate the opening backtick fence" do
        assert shape("```example `literal`\n#{'line' * 501}").oversize?
      end

      test "a table without outer pipes is recognized like the importer does" do
        rows = (1..6).map { |i| "row #{i} | x" }.join("\n")
        bare = "Name | Value\n--- | ---\n#{rows}"

        assert_not shape(bare).oversize?
        assert shape("Title\nName | Value\n--- | ---\n1 | 2").oversize?
        assert_not shape("Title\nthis | that, either way").oversize?
        assert shape("Name | Value\n--- | ---\n1 | 2\na remark\nb\nc").oversize?
        assert shape("```\na\n```\n```\nb\n```").oversize?
      end

      test "splits the first line from the body" do
        split = shape("\n\n## Design notes  \r\nfirst\r\n\r\nsecond\n")

        assert_equal "Design notes", split.title
        assert_equal "first\n\nsecond\n", split.body
        assert split.title_like?
      end

      test "the title boundary uses physical lines and resolves Markdown references" do
        prefix = "[guide]: /guide\n\n---\n\n"
        assert_not shape("#{prefix}Read [the\nguide][guide]\nDetails").title_like?
        assert_not shape("#{prefix}Read **the\nguide**\nDetails").title_like?
        assert shape("#{prefix}Read [the guide][guide]\nDetails").title_like?
      end

      test "an empty document has an empty title and body" do
        assert_equal "", shape("").title
        assert_equal "", shape("").body
        assert_not shape("").title_like?
      end

      test "a first line that is not a short title is not title-like" do
        assert_not shape("x" * 101).title_like?
        assert shape("x" * 100).title_like?
        [ "- bullet", "* bullet", "+ bullet", "| a | b |", "```ruby", "~~~", "![a](b)" ].each do |first|
          assert_not shape("#{first}\nbody").title_like?, first
        end
        assert shape("**Bold** title\nbody").title_like?
      end
    end
  end
end
