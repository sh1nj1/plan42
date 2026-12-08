# frozen_string_literal: true

module Collavre
  module Tools
    # How an agent writes a slide layout through creative_create_service and
    # creative_update_service. Raw HTML passes through the Markdown render, then
    # the description sanitizer keeps classes and data-ppt-* attributes but only
    # color/background-color inline styles, so layout must travel as data.
    module SlideHtmlGuide
      DESCRIPTION = "Slide layouts: you may pass raw `.ppt-slide` HTML (as produced by PPT import), e.g. " \
        "<div class=\"ppt-slide ppt-slide--wide\" data-ppt-slide=\"1\" data-ppt-width=\"12192000\" " \
        "data-ppt-height=\"6858000\" data-ppt-format=\"{...}\"><div class=\"ppt-slide-layout\">" \
        "<div class=\"ppt-slide-element ppt-slide-title\" data-ppt-format=\"{&quot;x&quot;:10,&quot;y&quot;:10," \
        "&quot;w&quot;:80,&quot;h&quot;:20}\">...</div></div></div>. Position and size go in classes and the " \
        "HTML-escaped JSON of data-ppt-format (x/y/w/h in percent of the slide); inline style keeps only color " \
        "and background-color, and scripts/event handlers are removed. Keep the slide HTML free of blank lines, " \
        "or Markdown ends the HTML block and renders the rest as text. Slide creatives cannot be edited in the " \
        "rich text editor, so rewrite the whole slide HTML to change it."
    end
  end
end
