# frozen_string_literal: true

module Collavre
  module Creatives
    # A slide's layout lives in `.ppt-slide` HTML (classes + data-ppt-*), which
    # the rich text editor cannot represent. The inline editor never loads it,
    # but a stale or crafted form post could still replace the slide with plain
    # paragraphs. Drop such a description change so the layout cannot be lost
    # through the inline editor path; agents rewrite slides through the MCP
    # tools, which do not go through here.
    module SlideDescriptionGuard
      DESCRIPTION_KEYS = %w[description markdown_source content_type_input markdown_editor].freeze

      module_function

      def slide?(html)
        html.to_s.include?("ppt-slide") && Loofah.fragment(html.to_s).at_css(".ppt-slide").present?
      end

      # `permitted` is a string-keyed params hash. Returns it unchanged unless it
      # would turn a slide description into something that is not a slide.
      def permit(base, permitted)
        return permitted unless permitted.keys.intersect?(DESCRIPTION_KEYS)
        return permitted unless slide?(base.description)
        return permitted if slide?(incoming_source(permitted))

        permitted.except(*DESCRIPTION_KEYS)
      end

      def incoming_source(permitted)
        permitted["content_type_input"] == "markdown" ? permitted["markdown_source"] : permitted["description"]
      end
    end
  end
end
