# frozen_string_literal: true

require "test_helper"

class PddStartHelperTest < ActionView::TestCase
  include Collavre::PddStartHelper

  setup do
    @user = users(:one)
    Collavre::Current.user = @user
    @creative = Collavre::Creative.create!(description: "Idea", user: @user)
  end

  teardown { Collavre::Current.reset }

  test "writers get a PDD button wired to the start endpoint" do
    html = I18n.with_locale(:ko) { render_pdd_start_action(@creative, true) }

    fragment = Nokogiri::HTML.fragment(html)
    button = fragment.at("button.pdd-start-btn")
    assert_equal "PDD", button.text
    assert_equal "button", button["type"]
    assert_equal "creatives--pdd-start", button["data-controller"]
    assert_equal "creatives--pdd-start#start", button["data-action"]
    assert_equal "/creatives/#{@creative.id}/pdd_start", button["data-creatives--pdd-start-url-value"]
    assert_equal "이 크리에이티브에서 PDD를 시작하지 못했습니다.", button["data-creatives--pdd-start-error-value"]
    assert_equal "이 크리에이티브에서 PPT 주도 개발(PDD) 시작", button["title"]
  end

  test "readers and decks, slides, rules and inboxes get no button" do
    assert_empty render_pdd_start_action(@creative, false)

    %w[deck slide workflow_rule inbox].each do |kind|
      @creative.update_column(:data, { "kind" => kind })
      assert_empty render_pdd_start_action(@creative.reload, true), kind
    end
  end

  test "the row places the button right after the chat button" do
    extend Collavre::CreativesHelper
    define_singleton_method(:svg_tag) { |*| "".html_safe }
    define_singleton_method(:turbo_stream_from) { |*| "".html_safe }

    html = render_creative_progress(@creative, has_children: false, can_write: true, can_feedback: true, unread_count: 0)

    buttons = Nokogiri::HTML.fragment(html).css(".creative-row-end > button").map { |button| button["class"] }
    assert_equal [ "comments-btn creative-action-btn no-comments", "pdd-start-btn creative-action-btn" ], buttons
  end
end
