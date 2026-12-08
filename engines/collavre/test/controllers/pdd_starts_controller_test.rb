# frozen_string_literal: true

require "test_helper"

class PddStartsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    sign_in_as(@owner, password: "password")
    @creative = Collavre::Creative.create!(description: "Checkout redesign", user: @owner)
  end

  test "starts PDD and returns the chat topic" do
    post pdd_start_creative_path(@creative), as: :json

    assert_response :success
    json = JSON.parse(response.body)
    @creative.reload
    assert @creative.deck?
    assert_equal @creative.main_topic.id, json["topic_id"]
    assert_equal @creative.id, json["creative_id"]
    assert_equal 2, @creative.comments.count
  end

  test "rejects creatives that cannot start PDD" do
    @creative.update_column(:data, { "kind" => "deck" })

    post pdd_start_creative_path(@creative), as: :json

    assert_response :unprocessable_entity
    assert JSON.parse(response.body)["error"].present?
  end

  test "requires write permission" do
    reader = users(:two)
    Collavre::CreativeShare.create!(creative: @creative, user: reader, permission: :read, shared_by: @owner)
    sign_out
    sign_in_as(reader, password: "password")

    post pdd_start_creative_path(@creative), as: :json

    assert_response :forbidden
    assert_not @creative.reload.deck?
  end

  test "returns not found for an unknown creative" do
    post pdd_start_creative_path(id: 0), as: :json

    assert_response :not_found
  end
end
