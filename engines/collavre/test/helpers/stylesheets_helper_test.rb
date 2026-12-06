require "test_helper"

class Collavre::StylesheetsHelperTest < ActionView::TestCase
  test "engine exposes the helper to every view context" do
    assert_includes ActionView::Base.ancestors, Collavre::StylesheetsHelper
  end

  test "host view context responds without including Collavre::ApplicationHelper" do
    lookup_context = ActionView::LookupContext.new([])
    host_view = ActionView::Base.with_empty_template_cache.new(lookup_context, {}, nil)

    assert_not_includes host_view.class.ancestors, Collavre::ApplicationHelper
    assert_respond_to host_view, :collavre_stylesheets
  end

  test "collavre_stylesheets renders every engine stylesheet" do
    html = collavre_stylesheets
    assert_select Nokogiri::HTML.fragment(html), 'link[href*="collavre/attachment_card"]', count: 1

    Collavre::StylesheetsHelper::COLLAVRE_STYLESHEETS.each do |sheet|
      assert_includes html, sheet
    end
  end

  test "host layout includes gateway styles without a head content slot" do
    lookup_context = ActionView::LookupContext.new([])
    host_view = ActionView::Base.with_empty_template_cache.new(lookup_context, {}, nil)

    html = host_view.render(inline: "<head><%= collavre_stylesheets %></head>")
    links = Nokogiri::HTML(html).css('head link[href*="collavre/agent_gateways"]')

    assert_equal 1, links.size
    assert_equal "stylesheet", links.first["rel"]
  end

  test "collavre_stylesheets renders print stylesheets with print media" do
    html = collavre_stylesheets

    Collavre::StylesheetsHelper::COLLAVRE_PRINT_STYLESHEETS.each do |sheet|
      assert_match(/#{Regexp.escape(sheet)}[^>]*media="print"/, html)
    end
  end

  test "Collavre::ApplicationHelper keeps the stylesheet helper" do
    assert_includes Collavre::ApplicationHelper.ancestors, Collavre::StylesheetsHelper
  end

  test "collavre_stylesheets expands split groups into their partials in order" do
    html = collavre_stylesheets
    partials = Collavre::StylesheetsHelper::COLLAVRE_STYLESHEET_GROUPS.fetch("collavre/comments_popup")
    hrefs = Nokogiri::HTML.fragment(html).css("link").map { |link| link["href"] }
    popup_hrefs = hrefs.grep(%r{/collavre/comments_popup[/-]})

    assert_equal partials.size, popup_hrefs.size
    partials.zip(popup_hrefs).each do |partial, href|
      assert_includes href, partial
    end
    assert_operator hrefs.index { |href| href.match?(%r{/collavre/popup[-.]}) },
                    :<, hrefs.index { |href| href.include?(partials.first) }
    assert_operator hrefs.index { |href| href.include?(partials.last) },
                    :<, hrefs.index { |href| href.include?("collavre/workspace") }
  end

  test "collavre_stylesheet_link_tag expands a group and forwards options" do
    html = collavre_stylesheet_link_tag("collavre/comments_popup", media: "all")
    links = Nokogiri::HTML.fragment(html).css("link")
    partials = Collavre::StylesheetsHelper::COLLAVRE_STYLESHEET_GROUPS.fetch("collavre/comments_popup")

    assert_equal partials.size, links.size
    assert(links.all? { |link| link["media"] == "all" })
  end

  test "collavre_stylesheet_link_tag links a plain stylesheet once" do
    links = Nokogiri::HTML.fragment(collavre_stylesheet_link_tag("collavre/mention_menu")).css("link")

    assert_equal 1, links.size
    assert_includes links.first["href"], "collavre/mention_menu"
  end

  test "each group manifest imports the same partials in the same order" do
    stylesheets = Collavre::Engine.root.join("app/assets/stylesheets")

    Collavre::StylesheetsHelper::COLLAVRE_STYLESHEET_GROUPS.each do |group, partials|
      manifest = stylesheets.join("#{group}.css").read
      group_dir = File.basename(group)
      imported = manifest.scan(/@import url\("([^"]+)\.css"\)/).flatten

      assert_equal partials.map { |partial| partial.delete_prefix("#{File.dirname(group)}/") }, imported
      partials.each do |partial|
        assert stylesheets.join("#{partial}.css").file?, "missing partial #{partial}.css"
        assert partial.start_with?("#{File.dirname(group)}/#{group_dir}/")
      end
    end
  end
end
