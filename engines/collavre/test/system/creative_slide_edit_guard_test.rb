require_relative "../application_system_test_case"

# A `.ppt-slide` creative must never open in the rich text editor, which would
# keep only its text and destroy the layout on save.
class CreativeSlideEditGuardTest < ApplicationSystemTestCase
  SLIDE = '<div class="ppt-slide ppt-slide--wide" data-ppt-slide="1" data-ppt-width="12192000" ' \
    'data-ppt-height="6858000" data-ppt-format="{&quot;background&quot;:&quot;#ffffff&quot;}">' \
    '<div class="ppt-slide-layout"><div class="ppt-slide-element ppt-slide-title" ' \
    'data-ppt-format="{&quot;x&quot;:10,&quot;y&quot;:10,&quot;w&quot;:80,&quot;h&quot;:20}"><p>Slide title</p></div></div></div>'

  setup do
    @user = User.create!(
      email: "slide-guard@example.com",
      password: SystemHelpers::PASSWORD,
      name: "Slide User",
      email_verified_at: Time.current,
      notifications_enabled: false
    )
    @slide = Creative.create!(description: SLIDE, user: @user, progress: 0.0)
    @plain = Creative.create!(description: "<p>Plain text</p>", user: @user)
    @original = @slide.reload.description

    resize_window_to
    sign_in_via_ui(@user)
    visit collavre.creatives_path
  end

  test "a slide shows a notice instead of the editor and keeps its layout when progress changes" do
    open_inline_editor(@slide)

    assert_selector "#inline-slide-notice", visible: true,
      text: I18n.t("collavre.creatives.inline_editor.slide_locked_notice")
    assert_no_selector "[data-lexical-editor-root]", visible: true
    assert_no_selector "#markdown-editor-wrapper", visible: true
    assert_no_selector "#inline-toggle-markdown", visible: true

    find("label[for='inline-creative-progress']").click
    wait_for_network_idle(timeout: 10)
    find("#inline-close", wait: 5).click
    wait_for_network_idle(timeout: 10)

    assert_equal 1.0, @slide.reload.progress
    assert_equal @original, @slide.description
  end

  test "a regular creative still opens the rich editor" do
    open_inline_editor(@plain)

    assert_selector "[data-lexical-editor-root][data-editor-ready='true'] .lexical-content-editable", wait: 10
    assert_no_selector "#inline-slide-notice", visible: true
  end

  private

  def open_inline_editor(creative)
    page.document.synchronize(5) do
      find("#creative-#{creative.id}").hover
      find("#creative-#{creative.id} .edit-inline-btn", wait: 5).click
    end
    assert_selector "#inline-edit-form-element", wait: 5
  end
end
