require_relative "../application_system_test_case"

class PddStartSystemTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(
      email: "pdd-start@example.com",
      password: SystemHelpers::PASSWORD,
      name: "PddStartUser",
      email_verified_at: Time.current,
      notifications_enabled: false,
      locale: "en"
    )
    @creative = Creative.create!(description: "Checkout redesign", user: @user)
    # The chat would otherwise reopen here; PDD has to land on its kickoff topic.
    side_topic = Collavre::Topic.create!(creative: @creative, name: "Side topic", user: @user)
    Collavre::UserCreativePreference.create!(creative: @creative, user: @user, last_topic: side_topic)

    resize_window_to
    sign_in_via_ui(@user)
  end

  test "the slide view's PDD button turns a creative into a deck and the chat shows the system context first" do
    visit root_path
    within("#creative-#{@creative.id}") { assert_no_selector ".pdd-start-btn, #slide-pdd-start", visible: :all }

    visit collavre.slide_view_creative_path(@creative)
    assert_no_selector "#slide-approval", visible: :all
    controls = all("#slide-controls > button", visible: :all).map { |button| button[:id] }
    assert_equal %w[slide-prev slide-chat-toggle slide-pdd-start slide-next], controls
    start_pdd
    assert_no_selector "#slide-pdd-start"
    assert_no_current_path(/topic_id=/, wait: 10)

    within_frame(find("#slide-chat iframe.slide-chat-frame")) do
      assert_selector "#comments-popup", wait: 10
      assert_selector "#comments-popup", text: "Set up the PDD template and workflow rules. You can start the review.", wait: 10
      assert_selector "#comment-topics .topic-tag.active[data-id='#{@creative.main_topic.id}']", wait: 10
      # The self-context chip always leads; linked contexts follow, system ones first.
      chip = find("#comment-contexts .context-chip[data-context-id]", match: :first, wait: 10)
      assert_equal "true", chip["data-system"]
      assert_equal "System", chip.find(".context-system-badge").text
      # A writer can remove it from the deck that registered it, but never reorder it.
      assert_selector "#{SYSTEM_CHIP} .delete-context-btn", count: 1
      assert_no_selector "#{SYSTEM_CHIP}[draggable]"
    end

    @creative.reload
    assert @creative.deck?
    assert_equal [ Collavre::Pdd::Template.find(@user).id ], @creative.system_context_ids
  end

  test "a writer removes the system context from the deck's chat after confirming" do
    visit collavre.slide_view_creative_path(@creative)
    start_pdd

    within_frame(find("#slide-chat iframe.slide-chat-frame")) do
      find("#{SYSTEM_CHIP} .delete-context-btn", wait: 10).click
      assert_selector "dialog[role='alertdialog'] .confirm-dialog-message",
        text: I18n.t("collavre.contexts.remove_system_confirm")
      find("dialog[role='alertdialog'] .modal-dialog-btn-secondary").click
      assert_no_selector "dialog[role='alertdialog']"
      assert_selector SYSTEM_CHIP

      find("#{SYSTEM_CHIP} .delete-context-btn").click
      find("dialog[role='alertdialog'] .modal-dialog-btn-danger").click
      assert_no_selector SYSTEM_CHIP, wait: 10
    end

    @creative.reload
    assert @creative.deck?
    assert_empty @creative.system_context_ids
  end

  private

  SYSTEM_CHIP = "#comment-contexts .context-chip[data-system]".freeze

  # Clicks PDD in the slide view and waits for the reload as a deck with its chat open.
  def start_pdd
    find("#slide-pdd-start", text: "PDD").click
    assert_selector "#slide-approval", visible: :all, wait: 10
    assert_selector "#slide-chat:not([hidden]) iframe.slide-chat-frame", wait: 10
  end
end
