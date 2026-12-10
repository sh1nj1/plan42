require "test_helper"

class SlideViewChannelTest < ActionCable::Channel::TestCase
  tests Collavre::SlideViewChannel

  test "sends a page turn to the user's windows on that deck, naming the window that made it" do
    owner = users(:one)
    stub_connection current_user: owner
    subscribe root_id: "9"
    assert subscription.confirmed?
    assert_has_stream_for [ owner.id, "9" ]

    assert_broadcast_on(Collavre::SlideViewChannel.broadcasting_for([ owner.id, "9" ]), index: 3, sender: "window-a") do
      perform :change, index: 3, sender: "window-a"
    end
  end
end
