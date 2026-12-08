require "test_helper"

module Collavre
  module Creatives
    class SlideDescriptionGuardTest < ActiveSupport::TestCase
      SLIDE = '<div class="ppt-slide"><div class="ppt-slide-layout"><p>t</p></div></div>'
      Base = Struct.new(:description)

      test "slide? needs a real .ppt-slide element" do
        assert SlideDescriptionGuard.slide?(SLIDE)
        assert_not SlideDescriptionGuard.slide?(nil)
        assert_not SlideDescriptionGuard.slide?("<p>About ppt-slide markup</p>")
        assert_not SlideDescriptionGuard.slide?('<div class="ppt-slide-notes">n</div>')
      end

      test "params without description fields pass through" do
        permitted = { "progress" => "1" }
        assert_same permitted, SlideDescriptionGuard.permit(Base.new(SLIDE), permitted)
      end

      test "a non-slide creative accepts any description" do
        permitted = { "description" => "<p>x</p>" }
        assert_same permitted, SlideDescriptionGuard.permit(Base.new("<p>old</p>"), permitted)
      end

      test "a slide may be replaced by another slide in HTML or Markdown" do
        html = { "description" => SLIDE, "content_type_input" => "html" }
        markdown = { "content_type_input" => "markdown", "markdown_source" => SLIDE, "description" => "<p>t</p>" }

        assert_same html, SlideDescriptionGuard.permit(Base.new(SLIDE), html)
        assert_same markdown, SlideDescriptionGuard.permit(Base.new(SLIDE), markdown)
      end

      test "flattening a slide drops every description field and keeps the rest" do
        permitted = {
          "description" => "<p>t</p>", "content_type_input" => "markdown", "markdown_source" => "t",
          "markdown_editor" => "rich", "progress" => "1"
        }

        assert_equal({ "progress" => "1" }, SlideDescriptionGuard.permit(Base.new(SLIDE), permitted))
      end
    end
  end
end
