# frozen_string_literal: true

require "test_helper"

class SystemContextsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @writer = users(:two)
    Collavre::Current.user = @owner
    @guide = Collavre::Creative.create!(description: "PDD template", user: @owner)
    @deck = Collavre::Creative.create!(description: "Deck", user: @owner,
                                       data: { "system_context_ids" => [ @guide.id ], "disabled_context_ids" => [ @guide.id ] })
    @slide = Collavre::Creative.create!(description: "Slide", user: @owner, parent: @deck)
    Collavre::Current.reset
  end

  test "a writer removes a system context from the creative that registered it" do
    share(@writer, :write)
    sign_in_as(@writer, password: "password")

    get contexts_creative_path(@deck), headers: { "ACCEPT" => "application/json" }
    json = JSON.parse(response.body)
    assert_not json["can_manage"]
    assert_equal [ true ], json["contexts"].map { |ctx| ctx["removable"] }

    delete system_context_creative_path(@deck, context_id: @guide.id), as: :json

    assert_response :no_content
    @deck.reload
    assert_empty @deck.system_context_ids
    assert_empty @deck.disabled_context_ids
    assert_not @deck.data.key?("system_context_ids")
    assert_empty @slide.reload.ordered_context_ids
  end

  test "an inherited system context is not removable from a descendant" do
    sign_in_as(@owner, password: "password")

    get contexts_creative_path(@slide), headers: { "ACCEPT" => "application/json" }
    assert_equal [ false ], JSON.parse(response.body)["contexts"].map { |ctx| ctx["removable"] }

    delete system_context_creative_path(@slide, context_id: @guide.id), as: :json

    assert_response :not_found
    assert_equal [ @guide.id ], @deck.reload.system_context_ids
  end

  test "a reader cannot remove a system context" do
    share(@writer, :read)
    sign_in_as(@writer, password: "password")

    get contexts_creative_path(@deck), headers: { "ACCEPT" => "application/json" }
    assert_equal [ false ], JSON.parse(response.body)["contexts"].map { |ctx| ctx["removable"] }

    delete system_context_creative_path(@deck, context_id: @guide.id), as: :json

    assert_response :forbidden
    assert JSON.parse(response.body)["error"].present?
    assert_equal [ @guide.id ], @deck.reload.system_context_ids
  end

  test "agents cannot remove system contexts, whatever their permission" do
    bot = users(:ai_bot)
    share(bot, :admin)

    assert_not Collavre::Creatives::ContextList.system_context_remover?(@deck, bot)
    assert_not Collavre::Creatives::ContextList.system_context_remover?(@deck, nil)
    assert Collavre::Creatives::ContextList.system_context_remover?(@deck, @owner)
  end

  test "returns not found for an unknown creative" do
    sign_in_as(@owner, password: "password")

    delete system_context_creative_path(id: 0, context_id: @guide.id), as: :json

    assert_response :not_found
  end

  private

  def share(user, permission)
    Collavre::CreativeShare.create!(creative: @deck, user: user, permission: permission, shared_by: @owner)
  end
end
