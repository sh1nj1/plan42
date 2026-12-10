# frozen_string_literal: true

module Collavre
  module Comments
    # Line diff of two message bodies for the inline-thread proposal card:
    # [[:same | :removed | :added, line], …] trimmed to the changed lines and
    # CONTEXT lines around them, with :gap rows where unchanged lines were cut.
    class LineDiff
      CONTEXT = 1
      # The LCS table is lines × lines; past this the diff is shown as a full
      # replacement instead of being computed.
      MAX_CELLS = 250_000

      def self.call(before, after)
        new(before.to_s.lines(chomp: true), after.to_s.lines(chomp: true)).hunks
      end

      def initialize(before, after)
        @before = before
        @after = after
      end

      def hunks
        rows = operations
        keep = kept_indexes(rows)
        return [] if keep.empty?

        rows.each_with_index.with_object([]) do |(row, index), result|
          if keep.include?(index)
            result << row
          elsif result.last&.first != :gap
            result << [ :gap, nil ]
          end
        end
      end

      private

      def kept_indexes(rows)
        rows.each_index.select { |index| rows[index].first != :same }
            .flat_map { |index| ((index - CONTEXT)..(index + CONTEXT)).to_a }.to_set
      end

      def operations
        return replacement if @before.size * @after.size > MAX_CELLS

        table = lcs_table
        rows = []
        i = j = 0
        while i < @before.size && j < @after.size
          if @before[i] == @after[j]
            rows << [ :same, @before[i] ]
            i += 1
            j += 1
          elsif table[i + 1][j] >= table[i][j + 1]
            rows << [ :removed, @before[i] ]
            i += 1
          else
            rows << [ :added, @after[j] ]
            j += 1
          end
        end
        rows + tail(@before, i, :removed) + tail(@after, j, :added)
      end

      def tail(lines, from, kind)
        lines.drop(from).map { |line| [ kind, line ] }
      end

      def replacement
        tail(@before, 0, :removed) + tail(@after, 0, :added)
      end

      # table[i][j] = LCS length of before[i..] and after[j..].
      def lcs_table
        table = Array.new(@before.size + 1) { Array.new(@after.size + 1, 0) }
        (@before.size - 1).downto(0) do |i|
          (@after.size - 1).downto(0) do |j|
            table[i][j] = @before[i] == @after[j] ? table[i + 1][j + 1] + 1 : [ table[i + 1][j], table[i][j + 1] ].max
          end
        end
        table
      end
    end
  end
end
