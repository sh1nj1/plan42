require "test_helper"

module Collavre
  module Tools
    # Agents write slide layouts through the MCP creative tools. The layout lives
    # in classes and data-ppt-* attributes, so both must survive the Markdown
    # render and the description sanitizer.
    class SlideHtmlPreservationTest < ActiveSupport::TestCase
      FORMAT = { x: 10.0, y: 12.5, w: 80.0, h: 20.0, fill: "#112233" }.to_json

      # Same shape as PptRenderer#render_slide output: a multi-line opening tag,
      # nested positioned elements and trailing speaker notes.
      SLIDE_HTML = <<~HTML.strip
        <div class="ppt-slide ppt-slide--wide" data-ppt-slide="1"
             data-ppt-width="12192000" data-ppt-height="6858000" data-ppt-format="#{ERB::Util.html_escape({ background: '#ffffff' }.to_json)}">
          <div class="ppt-slide-layout"><div class="ppt-slide-element ppt-slide-title ppt-col-2 ppt-col-span-10" data-ppt-format="#{ERB::Util.html_escape(FORMAT)}"><p><span style="color: #ff0000; position: absolute">Quarterly plan</span></p></div><div class="ppt-slide-element ppt-slide-text"><ul><li>First point</li></ul></div></div>
        </div>
        <div class="ppt-slide-notes"><h3>Speaker notes</h3><p>Say hello</p></div>
      HTML

      setup do
        @user = User.create!(name: "Slide Agent", email: "slide_agent@example.com", password: "password123")
        Current.user = @user
        @parent = Creative.create!(description: "<p>Deck</p>", user: @user)
      end

      teardown do
        Current.user = nil
      end

      test "creative_create_service keeps slide classes and data-ppt attributes" do
        result = CreativeCreateService.new.call(description: SLIDE_HTML, parent_id: @parent.id)

        assert result[:success], result.inspect
        assert_slide_preserved Creative.find(result[:id]).description
      end

      test "creative_update_service keeps slide classes and data-ppt attributes" do
        child = Creative.create!(description: "<p>Draft</p>", user: @user, parent: @parent)

        result = CreativeUpdateService.new.call(id: child.id, description: SLIDE_HTML)

        assert result[:success], result.inspect
        assert_slide_preserved child.reload.description
      end

      test "slide HTML written by a tool still drops scripts, handlers and layout styles" do
        hostile = SLIDE_HTML.sub(
          '<div class="ppt-slide-layout">',
          '<div class="ppt-slide-layout" onclick="alert(1)" style="position: fixed; color: red"><script>alert(1)</script>'
        )

        result = CreativeCreateService.new.call(description: hostile, parent_id: @parent.id)
        html = Creative.find(result[:id]).description

        assert_not_includes html, "<script"
        assert_not_includes html, "onclick"
        assert_not_includes html, "position"
        assert_slide_preserved html
      end

      test "the tool descriptions tell agents how to pass slide HTML" do
        [ CreativeCreateService, CreativeUpdateService ].each do |tool|
          metadata = tool.tool_metadata
          description = metadata[:params].find { |param| param[:name] == :description }[:description]

          assert_includes metadata[:description], ".ppt-slide"
          assert_includes description, SlideHtmlGuide::DESCRIPTION
          assert_includes description, "data-ppt-format"
          assert_includes description, "blank lines"
        end
      end

      test "a blank line inside slide HTML ends the HTML block, as the guide warns" do
        html = MarkdownConverter.markdown_to_html(%(<div class="ppt-slide">\n  <p>a</p>\n\n    <div class="b">b</div>\n</div>))

        assert_includes html, "<pre><code>"
      end

      private

      def assert_slide_preserved(html)
        doc = Nokogiri::HTML5.fragment(html)
        slide = doc.at_css("div.ppt-slide.ppt-slide--wide")
        assert slide, "ppt-slide wrapper missing in #{html}"
        assert_equal "1", slide["data-ppt-slide"]
        assert_equal "12192000", slide["data-ppt-width"]
        assert_equal "6858000", slide["data-ppt-height"]
        assert_equal({ "background" => "#ffffff" }, JSON.parse(slide["data-ppt-format"]))

        title = slide.at_css(".ppt-slide-layout > .ppt-slide-element.ppt-slide-title.ppt-col-2.ppt-col-span-10")
        assert title, "positioned title missing in #{html}"
        assert_equal JSON.parse(FORMAT), JSON.parse(title["data-ppt-format"])
        assert_equal "color:#ff0000;", title.at_css("span")["style"]
        assert slide.at_css(".ppt-slide-element.ppt-slide-text li"), "text element missing in #{html}"
        assert doc.at_css(".ppt-slide-notes h3"), "speaker notes missing in #{html}"
      end
    end
  end
end
