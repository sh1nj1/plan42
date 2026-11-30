require "test_helper"

# The CSP script-src policy has no 'unsafe-inline'/'unsafe-hashes', so the
# browser blocks inline event handler attributes (onclick="..." etc.). Wire
# behaviour through Stimulus data-action instead.
class InlineEventHandlersTest < ActiveSupport::TestCase
  # Inside a tag, step over quoted values and ERB tags as whole units so a
  # ">" inside them (e.g. data-action="click->a#open", <%= a => b %>) does not
  # end the tag scan early. The ERB branch uses the unrolled
  # "<%[^%]*%+(?:[^%>][^%]*%+)*>" form so each character has exactly one way
  # to match, avoiding exponential backtracking on inputs like "<%%><%%><%...".
  INLINE_HANDLER = /<[a-z](?:"[^"]*"|'[^']*'|<%[^%]*%+(?:[^%>][^%]*%+)*>|[^'"<>])*?\son[a-z]+\s*=/i

  test "views do not use inline event handler attributes" do
    views = Dir[Rails.root.join("{app,engines/*/app}/views/**/*.erb")]
    assert_not_empty views

    offenders = views.select { |path| File.read(path).match?(INLINE_HANDLER) }

    assert_empty offenders.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }
  end

  test "pattern detects inline handlers and ignores data-action" do
    assert_match INLINE_HANDLER, %(<button class="x" onclick="go()">)
    assert_match INLINE_HANDLER, %(<img src="a.png"\n  onerror="x()">)
    assert_no_match INLINE_HANDLER, %(<button data-action="click->a#open">)
    assert_match INLINE_HANDLER, %(<button data-action="click->a#open" onclick="go()">)
    assert_match INLINE_HANDLER, %(<button data-action='click->a#open' onclick="go()">)
    assert_match INLINE_HANDLER, %(<div <%= tag_options(a => b) %> onclick="go()">)
    assert_match INLINE_HANDLER, %(<div <%= a %><%= b %>\n  <%= "x%y" %> onclick="go()">)
    assert_no_match INLINE_HANDLER, %(<div <%= a %><%= b %> data-x="1">)
    assert_no_match INLINE_HANDLER, "<a<%" + ("%><%" * 5000)
    assert_no_match INLINE_HANDLER, %(<p>Click on=this</p>)
    assert_no_match INLINE_HANDLER, %(<a title="x > y" data-on="1">on=z</a>)
  end
end
