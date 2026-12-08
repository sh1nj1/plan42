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
    assert_equal %w[slide-chat-toggle slide-pdd-start], controls
    find("#slide-pdd-start", text: "PDD").click

    # The slide view reloads as a deck: the Approve controls appear, PDD goes away.
    assert_selector "#slide-approval", visible: :all, wait: 10
    assert_no_selector "#slide-pdd-start"
    assert_no_current_path(/topic_id=/, wait: 10)
    assert_selector "#slide-chat:not([hidden]) iframe.slide-chat-frame", wait: 10

    within_frame(find("#slide-chat iframe.slide-chat-frame")) do
      assert_selector "#comments-popup", wait: 10
      assert_selector "#comments-popup", text: "Set up the PDD template and workflow rules. You can start the review.", wait: 10
      assert_selector "#comment-topics .topic-tag.active[data-id='#{@creative.main_topic.id}']", wait: 10
      # The self-context chip always leads; linked contexts follow, system ones first.
      chip = find("#comment-contexts .context-chip[data-context-id]", match: :first, wait: 10)
      assert_equal "true", chip["data-system"]
      assert_equal "System", chip.find(".context-system-badge").text
      assert_no_selector "#comment-contexts .context-chip[data-system] .delete-context-btn"
      assert_no_selector "#comment-contexts .context-chip[data-system][draggable]"
    end

    @creative.reload
    assert @creative.deck?
    assert_equal [ Collavre::Pdd::Template.find(@user).id ], @creative.system_context_ids
  end
end
