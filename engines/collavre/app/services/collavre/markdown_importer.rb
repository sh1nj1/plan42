module Collavre
  class MarkdownImporter
    # Matches horizontal rules: ---, ***, ___ (with optional spaces)
    HORIZONTAL_RULE_REGEX = /^\s*([-*_])\s*\1\s*\1[\s\1]*$/

    CODE_FENCE_REGEX = /^(\s*)(`{3,}|~{3,})(.*)$/

    def self.import(content, parent:, user:, create_root: false, progress: nil, reference_definitions: nil, preserve_blocks: false, strict: false)
      lines = content.to_s.lines
      blocks = preserve_blocks ? MarkdownImportBlocks.find(content) : {}
      image_refs = extract_data_image_references!(lines, blocks)
      render_inline = ->(fragment) { render_fragment(fragment, image_refs, reference_definitions) }
      child_options = { progress: progress, strict: strict }
      created = []
      # Per-parent sequence counters. closure_tree orders siblings by the
      # `sequence` column (default 0), but plain Creative.create never assigns
      # it — so without this every imported sibling would share sequence 0 and
      # fall back to a DB-defined tie-break (stable on SQLite, arbitrary on
      # Postgres), corrupting document order. Assign contiguous values here.
      seq = {}
      root = parent
      i = 0
      if create_root
        while i < lines.size && lines[i].strip.empty?
          i += 1
        end
        if i < lines.size && lines[i] !~ /^\s*#/ && lines[i] !~ /^\s*[-*+]/
          page_title = lines[i].strip
          root = create_child(user: user, parent: parent, description: page_title, seq: seq, **child_options)
          created << root
          i += 1
        end
      end
      stack = [ [ 0, root ] ]
      while i < lines.size
        line = lines[i]

        if (block = blocks[i])
          description, i = render_preserved_block(block, lines, i, &render_inline)
          created << create_child(user: user, parent: stack.last[1], description: description, seq: seq, **child_options)
          next
        end

        # Skip horizontal rules (---, ***, ___)
        if line =~ HORIZONTAL_RULE_REGEX
          i += 1
          next
        end

        # Handle fenced code blocks (``` or ~~~)
        if (fence_match = line.match(CODE_FENCE_REGEX))
          code_html, i = fenced_code_block(lines, i, fence_match)
          created << create_child(user: user, parent: stack.last[1], description: code_html, seq: seq, **child_options)
          next
        end

        if (table_data = parse_markdown_table(lines, i))
          table_html = build_table_html(table_data, &render_inline)
          new_parent = stack.any? ? stack.last[1] : root
          c = create_child(user: user, parent: new_parent, description: table_html, seq: seq, **child_options)
          created << c
          i = table_data[:next_index]
        elsif line =~ /^(#+)\s+(.*)$/
          level = $1.length
          desc = render_inline.call($2.strip)
          stack.pop while stack.any? && stack.last[0] >= level
          new_parent = stack.any? ? stack.last[1] : root
          c = create_child(user: user, parent: new_parent, description: desc, seq: seq, **child_options)
          created << c
          stack << [ level, c ]
          i += 1
        elsif line =~ /^([ \t]*)([-*+])\s+(.*)$/
          indent = $1.length
          desc = render_inline.call($3.strip)
          bullet_level = 10 + indent / 2
          stack.pop while stack.any? && stack.last[0] >= bullet_level
          new_parent = stack.any? ? stack.last[1] : root
          c = create_child(user: user, parent: new_parent, description: desc, seq: seq, **child_options)
          created << c
          stack << [ bullet_level, c ]
          i += 1
        elsif !line.strip.empty?
          desc = render_inline.call(line.strip)
          new_parent = stack.any? ? stack.last[1] : root
          c = create_child(user: user, parent: new_parent, description: desc, seq: seq, **child_options)
          created << c
          i += 1
        else
          i += 1
        end
      end

      # Broadcast all created creatives in a single batch job to guarantee
      # parent-before-child ordering (prevents silent drops in frontend)
      Creative::RealtimeBroadcastable.broadcast_batch_created(created)

      created
    end

    def self.fenced_code_block(lines, index, fence_match)
      closing_index = code_fence_end(lines, index, fence_match[2])
      code = lines[(index + 1)...closing_index].join
      [ build_code_block_html(code, fence_match[3].strip), closing_index + 1 ]
    end
    private_class_method :fenced_code_block

    def self.code_fence_end(lines, index, marker)
      ((index + 1)...lines.size).find do |line_index|
        closing_marker = lines[line_index][/^\s*(`{3,}|~{3,})\s*$/, 1]
        closing_marker&.start_with?(marker)
      end || lines.size
    end
    private_class_method :code_fence_end

    def self.render_preserved_block(block, lines, index)
      end_line = block.source_position[:end_line]
      description = if block.type == :code_block
        build_code_block_html(block.string_content)
      else
        yield lines[index...end_line].join
      end
      [ description, end_line ]
    end
    private_class_method :render_preserved_block

    def self.extract_data_image_references!(lines, blocks)
      image_refs = {}
      # CommonMark allows both the angle-bracket form `[alt]: <data:...>` and
      # the bare form `[alt]: data:image/...`, optionally followed by a title
      # (`"..."`, `'...'`, or `(...)`). Match both so reference-style data-URI
      # images survive the import path and resolve to attachments downstream
      # (mirrors MarkdownConverter#markdown_to_html).
      literal_end = 0
      lines.each_with_index do |ln, index|
        next if index < literal_end

        literal_end = literal_block_end(lines, index, blocks[index])
        next if index < literal_end

        if ln =~ /^\s*\[([^\]]+)\]:\s*(?:<\s*(data:image\/[^>]+?)\s*>|(data:image\/\S+))\s*(?:"[^"]*"|'[^']*'|\([^)]*\))?\s*$/
          image_refs[$1] = ($2 || $3).strip
          # Keep source positions stable when parsing identified code blocks.
          lines[index] = nil
        end
      end
      blocks.empty? ? lines.compact! : lines.map! { |line| line || "" }
      image_refs
    end
    private_class_method :extract_data_image_references!

    def self.literal_block_end(lines, index, block)
      return block.source_position[:end_line] if %i[code_block html_block].include?(block&.type)

      fence = lines[index].match(CODE_FENCE_REGEX)
      fence ? code_fence_end(lines, index, fence[2]) + 1 : index
    end
    private_class_method :literal_block_end

    def self.render_fragment(fragment, image_refs, reference_definitions)
      source = [ fragment, reference_definitions.presence ].compact.join("\n\n")
      ApplicationController.helpers.markdown_links_to_html(source, image_refs)
    end
    private_class_method :render_fragment

    # Creates a child under `parent` with an explicit `sequence`, tracking the
    # next value per parent in `seq`. The first time a parent is seen the
    # counter is seeded past any pre-existing children so an import into an
    # already-populated parent appends after them instead of colliding at 0.
    # A nil parent means a root-level import (top-level page with no parent_id);
    # closure_tree orders roots by `sequence` too, so seed from Creative.roots.
    def self.create_child(user:, parent:, description:, seq:, progress:, strict:)
      key = parent&.id
      unless seq.key?(key)
        siblings = parent ? parent.children : Creative.roots
        seq[key] = (siblings.maximum(:sequence) || -1) + 1
      end
      attributes = { user: user, parent: parent, description: description, sequence: seq[key], bulk_imported: true }
      # `progress` lets a caller file content under an existing Creative
      # without moving that Creative's rolled-up progress.
      attributes[:progress] = progress unless progress.nil?
      creative = strict ? Creative.create!(attributes) : Creative.create(attributes)
      seq[key] += 1
      creative
    end

    def self.build_code_block_html(code_content, language = nil)
      escaped_content = ERB::Util.html_escape(code_content)
      lang_class = language.present? ? " class=\"language-#{ERB::Util.html_escape(language)}\"" : ""
      "<pre><code#{lang_class}>#{escaped_content}</code></pre>"
    end

    def self.parse_markdown_table(lines, index)
      return nil if index >= lines.length
      header_line = lines[index]
      return nil unless table_row?(header_line)

      align_index = index + 1
      return nil if align_index >= lines.length
      alignment_line = lines[align_index]
      return nil unless alignment_row?(alignment_line)

      header_cells = split_markdown_table_row(header_line)
      alignments = parse_alignment_row(alignment_line, header_cells.length)

      rows = []
      data_index = align_index + 1
      while data_index < lines.length && table_row?(lines[data_index])
        rows << split_markdown_table_row(lines[data_index])
        data_index += 1
      end

      {
        header: header_cells,
        alignments: alignments,
        rows: rows,
        next_index: data_index
      }
    end

    def self.table_row?(line)
      return false if line.nil?
      stripped = line.strip
      return false if stripped.empty?
      stripped.include?("|") && split_markdown_table_row(line).any?
    end

    def self.alignment_row?(line)
      return false unless table_row?(line)
      split_markdown_table_row(line).all? do |cell|
        cell.strip =~ /^:?-{3,}:?$/
      end
    end

    def self.split_markdown_table_row(line)
      body = line.strip
      body = body.sub(/^\|/, "").sub(/\|\s*$/, "")
      return [] if body.strip.empty?
      body.split(/(?<!\\)\|/).map { |cell| cell.gsub(/\\\|/, "|").strip }
    end

    def self.parse_alignment_row(line, expected_count)
      cells = split_markdown_table_row(line)
      cells = cells.first(expected_count)
      cells.fill("", cells.length...expected_count)
      cells.map do |cell|
        trimmed = cell.strip
        left = trimmed.start_with?(":")
        right = trimmed.end_with?(":")
        if left && right
          :center
        elsif right
          :right
        elsif left
          :left
        else
          nil
        end
      end
    end

    def self.build_table_html(table_data)
      header_cells = table_data[:header]
      alignments = table_data[:alignments]
      rows = table_data[:rows]

      header_html = header_cells.map { |cell| yield(cell) }
      max_row_length = rows.map(&:length).max || 0
      column_count = [ header_html.length, max_row_length ].max

      row_html = rows.map do |row|
        normalized = row.first(column_count)
        normalized.fill("", normalized.length...column_count)
        normalized.map { |cell| yield(cell) }
      end

      column_count = [ column_count, alignments.length ].max
      alignments = alignments.first(column_count)
      alignments.fill(nil, alignments.length...column_count)

      build_html_table(header_html, row_html, alignments)
    end

    def self.build_html_table(header_html, rows_html, alignments)
      table = +"<table>\n"
      table << "  <thead>\n"
      table << "    <tr>"
      header_html.each_with_index do |cell, idx|
        table << table_cell_tag("th", cell, alignments[idx])
      end
      table << "</tr>\n"
      table << "  </thead>\n"
      unless rows_html.empty?
        table << "  <tbody>\n"
        rows_html.each do |row|
          table << "    <tr>"
          row.each_with_index do |cell, idx|
            table << table_cell_tag("td", cell, alignments[idx])
          end
          table << "</tr>\n"
        end
        table << "  </tbody>\n"
      end
      table << "</table>"
      table
    end

    def self.table_cell_tag(tag_name, content, alignment)
      align_attr = alignment ? " style=\"text-align: #{alignment};\"" : ""
      "<#{tag_name}#{align_attr}>#{content}</#{tag_name}>"
    end
  end
end
