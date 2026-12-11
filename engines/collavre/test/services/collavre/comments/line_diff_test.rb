# frozen_string_literal: true

require "test_helper"

module Collavre
  module Comments
    class LineDiffTest < ActiveSupport::TestCase
      test "shows changed lines with one line of context and gaps between hunks" do
        before = %w[a b c d e f g h].join("\n")
        after = %w[a B c d e f g h i].join("\n")

        assert_equal [
          [ :same, "a" ], [ :removed, "b" ], [ :added, "B" ], [ :same, "c" ],
          [ :gap, nil ],
          [ :same, "h" ], [ :added, "i" ]
        ], LineDiff.call(before, after)
      end

      test "handles pure removals, additions and no change" do
        assert_equal [ [ :same, "a" ], [ :removed, "b" ] ], LineDiff.call("a\nb", "a")
        assert_equal [ [ :added, "a" ] ], LineDiff.call(nil, "a")
        assert_equal [], LineDiff.call("a\nb", "a\nb")
      end

      test "falls back to a full replacement past the size cap" do
        before = Array.new(600) { |i| "old #{i}" }.join("\n")
        after = Array.new(600) { |i| "new #{i}" }.join("\n")
        rows = LineDiff.call(before, after)

        assert_equal 1200, rows.size
        assert_equal [ :removed, "old 0" ], rows.first
        assert_equal [ :added, "new 599" ], rows.last
      end
    end
  end
end
