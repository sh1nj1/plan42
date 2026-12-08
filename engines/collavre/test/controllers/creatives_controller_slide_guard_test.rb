require "test_helper"

# The inline editor never loads `.ppt-slide` HTML into Lexical, but a stale or
# crafted form post must not be able to replace the slide with plain text.
class CreativesControllerSlideGuardTest < ActionDispatch::IntegrationTest
  SLIDE = '<div class="ppt-slide ppt-slide--wide" data-ppt-slide="1" data-ppt-format="{&quot;background&quot;:&quot;#ffffff&quot;}">' \
    '<div class="ppt-slide-layout"><div class="ppt-slide-element ppt-slide-title" data-ppt-format="{&quot;x&quot;:10}">' \
    "<p>Title</p></div></div></div>"

  setup do
    @user = users(:one)
    sign_in_as @user, password: "password"
    @slide = Creative.create!(description: SLIDE, user: @user, progress: 0.0)
    @original = @slide.reload.description
  end

  test "an inline save that would flatten a slide keeps the layout but applies progress" do
    patch creative_url(@slide), params: {
      creative: { description: "<p>Title</p>", content_type_input: "html", progress: 1 }
    }, as: :json

    assert_response :success
    @slide.reload
    assert_equal @original, @slide.description
    assert_equal 1.0, @slide.progress
  end

  test "a Markdown save that would flatten a slide is dropped too" do
    patch creative_url(@slide), params: {
      creative: { content_type_input: "markdown", markdown_source: "Title", markdown_editor: "rich" }
    }, as: :json

    assert_response :success
    @slide.reload
    assert_equal @original, @slide.description
    assert_nil @slide.data&.dig("content_type")
  end

  test "resending the stored slide HTML with a progress change keeps it intact" do
    patch creative_url(@slide), params: {
      creative: { description: @original, content_type_input: "html", progress: 1 }
    }, as: :json

    assert_response :success
    @slide.reload
    assert_equal @original, @slide.description
    assert_equal 1.0, @slide.progress
  end

  test "a regular creative still accepts description edits" do
    plain = Creative.create!(description: "<p>Old</p>", user: @user)

    patch creative_url(plain), params: { creative: { description: "<p>New</p>", content_type_input: "html" } }, as: :json

    assert_response :success
    assert_equal "<p>New</p>", plain.reload.description
  end
end
