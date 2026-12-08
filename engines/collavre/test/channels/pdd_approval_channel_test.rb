require "test_helper"

class PddApprovalChannelTest < ActionCable::Channel::TestCase
  tests Collavre::PddApprovalChannel

  setup do
    @owner = users(:one)
    Collavre::Current.user = @owner
    @deck = Collavre::Creative.create!(description: "Deck", user: @owner, data: { "kind" => "deck" })
    Collavre::Current.reset
  end

  test "streams a readable deck, also through a link to it" do
    stub_connection current_user: @owner
    subscribe deck_id: @deck.id
    assert subscription.confirmed?
    assert_has_stream_for @deck

    link = Collavre::Creative.create!(user: @owner, origin: @deck)
    subscribe deck_id: link.id
    assert subscription.confirmed?
  end

  test "rejects guests, unreadable decks, other creatives and unknown ids" do
    stub_connection current_user: nil
    subscribe deck_id: @deck.id
    assert subscription.rejected?

    stub_connection current_user: users(:two)
    subscribe deck_id: @deck.id
    assert subscription.rejected?

    stub_connection current_user: @owner
    subscribe deck_id: Collavre::Creative.create!(description: "Plain", user: @owner).id
    assert subscription.rejected?
    subscribe deck_id: 0
    assert subscription.rejected?
  end
end
