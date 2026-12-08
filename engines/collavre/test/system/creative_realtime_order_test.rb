require_relative "../application_system_test_case"

class CreativeRealtimeOrderTest < ApplicationSystemTestCase
  test "reverse delivery of creations converges to the persisted sibling order" do
    user = User.create!(
      email: "realtime-order@example.com",
      password: SystemHelpers::PASSWORD,
      name: "Realtime Order",
      email_verified_at: Time.current,
      notifications_enabled: false
    )
    parent = Creative.create!(description: "Parent", user: user)
    anchor = Creative.create!(description: "Anchor", parent: parent, user: user)
    sign_in_via_ui(user)
    visit collavre.creative_path(parent)
    assert_selector "#creatives > creative-tree-row[creative-id='#{anchor.id}']"

    page.execute_script("document.getElementById('select-creative-btn').click()")
    check "select-all-creatives"
    assert_selector "#creative-#{anchor.id} .creative-row.selected"

    first = create_after(anchor, user, "First create")
    first_payload = creation_payload(first, anchor)
    second = create_after(anchor, user, "Second create")
    second_payload = creation_payload(second, anchor)

    page.execute_script(<<~JS, second_payload.to_json, first_payload.to_json)
      window.realtimeOrderProbe = true
      for (const data of arguments) {
        const stream = document.createElement('turbo-stream')
        stream.setAttribute('action', 'refresh_creative_tree')
        stream.setAttribute('target', 'creatives')
        stream.setAttribute('data', data)
        window.Turbo.renderStreamMessage(stream.outerHTML)
      }
    JS

    assert_selector "#creatives > creative-tree-row[creative-id='#{second.id}']:nth-of-type(2)"
    assert_selector "#creatives > creative-tree-row[creative-id='#{first.id}']:nth-of-type(3)"
    assert_selector "#creative-#{anchor.id} .creative-row.selected .select-creative-checkbox:checked"
    assert_no_selector "#creative-#{second.id} .select-creative-checkbox:checked"
    assert_no_selector "#creative-#{first.id} .select-creative-checkbox:checked"
    assert_unchecked_field "select-all-creatives"
    assert page.evaluate_script("window.realtimeOrderProbe")
  end

  private

  def create_after(anchor, user, description)
    Collavre::Creatives::CreateService.new(
      creative_params: { parent_id: anchor.parent_id, description: description },
      user: user,
      after_id: anchor.id
    ).call.creative
  end

  def creation_payload(creative, anchor)
    {
      action: "created",
      creative: creative.broadcast_node_payload.merge(after_id: anchor.id, previous_sibling_id: creative.previous_sibling&.id)
    }
  end
end
