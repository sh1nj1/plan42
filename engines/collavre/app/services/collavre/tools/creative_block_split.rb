# frozen_string_literal: true

module Collavre
  module Tools
    # Shared by creative_create_service and creative_update_service: content
    # longer than one block keeps its first line as the Creative's title and
    # the rest is filed under it as child Creatives, using the same breakdown
    # as creative_import_service.
    module CreativeBlockSplit
      BLOCK_GUIDE = "Before writing, read the parent and its siblings and match their shape: where the siblings " \
        "are one-line titles, write a one-line title and put the detail in child Creatives under it. " \
        "A Creative is one block: a title, or one short piece of information of at most " \
        "#{Creatives::BlockShape::MAX_LINES} lines. Content longer than that, or carrying an image, table or code " \
        "block besides its first line, is split automatically: the first line (#{Creatives::BlockShape::MAX_TITLE_CHARS} " \
        "characters or fewer, plain text or a heading) stays as this Creative's title and the rest is filed under " \
        "it as child Creatives (headings nest, each table or code block stays one block, plain lines become one " \
        "block each); the response lists them under `children`. A first line that is not a short title is refused. " \
        "One table or one code block on its own, raw HTML such as a slide, a Ruby tool definition and a " \
        "workflow_rule are stored whole."

      private

      # [shape, error]: the shape to split by (nil when the content is stored
      # as one block), or the error refusing content that needs a split but
      # does not start with a title.
      def block_split_plan(description, whole:, id:)
        return [ nil, nil ] if whole || description.blank?

        shape = Creatives::BlockShape.new(description)
        return [ nil, nil ] unless shape.oversize?
        return [ shape, nil ] if shape.title_like?

        [ nil, { error: block_split_message(:title_required, max: Creatives::BlockShape::MAX_TITLE_CHARS), id: id } ]
      end

      # New children take the title block's progress, so filing a body under a
      # Creative leaves its (and its ancestors') progress where it was.
      def file_block_body(shape, under:)
        created = MarkdownImporter.import(shape.body, parent: under, user: under.user, progress: under.progress,
                                          reference_definitions: shape.reference_definitions, preserve_blocks: true, strict: true)
        {
          split: true,
          note: block_split_message(:note),
          children: created.map { |c| { id: c.id, description: c.description.to_s.truncate(100), parent_id: c.parent_id } }
        }
      end

      def block_split_message(key, **options)
        I18n.t("collavre.tools.creative_block_split.#{key}", **options)
      end
    end
  end
end
