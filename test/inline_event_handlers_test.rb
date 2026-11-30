require "test_helper"

# The CSP script-src policy has no 'unsafe-inline'/'unsafe-hashes', so the
# browser blocks inline event handler attributes (onclick="..." etc.). Wire
# behaviour through Stimulus data-action instead.
class InlineEventHandlersTest < ActiveSupport::TestCase
  INLINE_HANDLER = /<[a-z][^>]*\son[a-z]+\s*=/im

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
    assert_no_match INLINE_HANDLER, %(<p>Click on=this</p>)
  end
end
