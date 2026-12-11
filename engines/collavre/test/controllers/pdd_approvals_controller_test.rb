# frozen_string_literal: true

require "test_helper"

class PddApprovalsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    sign_in_as(@owner, password: "password")
    Collavre::Current.set(user: @owner) do
      @deck = Collavre::Creative.create!(description: "Deck", user: @owner, data: { "kind" => "deck" })
      @problem = Collavre::Creative.create!(description: "Problem", user: @owner, parent: @deck)
      @section = Collavre::Creative.create!(description: "Section", user: @owner, parent: @deck)
      @detail = Collavre::Creative.create!(description: "Detail", user: @owner, parent: @section, progress: 1.0)
      Collavre::Creative.create!(description: "Note", user: @owner, parent: @deck, data: { "kind" => "plan" })
    end
  end

  test "reports the leaf slides' approvals of the deck, also through a slide's placement" do
    get pdd_approval_creative_path(@deck), as: :json

    assert_response :success
    json = JSON.parse(response.body)
    assert_equal({ "deck_id" => @deck.id, "approved" => 1, "total" => 2,
                   "slides" => { @problem.id.to_s => false, @detail.id.to_s => true }, "can_approve" => true }, json)

    link = Collavre::Creative.create!(user: @owner, origin: @deck)
    get pdd_approval_creative_path(link), as: :json
    assert_equal @deck.id, JSON.parse(response.body)["deck_id"]
  end

  test "a linked slide placed in the deck counts by its placement id with its origin's approval" do
    other = nil
    placement = nil
    nested = nil
    Collavre::Current.set(user: @owner) do
      other = Collavre::Creative.create!(description: "Other deck", user: @owner, data: { "kind" => "deck" })
      shared = Collavre::Creative.create!(description: "Shared", user: @owner, parent: other)
      placement = Collavre::Creative.create!(user: @owner, parent: @deck, origin: shared)
      grouped = Collavre::Creative.create!(description: "Grouped", user: @owner, parent: other)
      nested = Collavre::Creative.create!(description: "Nested", user: @owner, parent: grouped)
      Collavre::Creative.create!(user: @owner, parent: @deck, origin: grouped)
      Collavre::Creative.create!(user: @owner, parent: grouped, origin: grouped)
    end

    get pdd_approval_creative_path(@deck), as: :json
    slides = JSON.parse(response.body)["slides"]
    assert_equal [ @problem.id, @detail.id, placement.id, nested.id ].map(&:to_s).sort, slides.keys.sort
    assert_equal false, slides[placement.id.to_s]

    patch creative_path(placement), params: { creative: { progress: 1 } }, as: :json
    assert_response :success

    get pdd_approval_creative_path(@deck), as: :json
    json = JSON.parse(response.body)
    assert_equal true, json["slides"][placement.id.to_s]
    assert_equal 2, json["approved"]
  end

  test "approving a slide is an ordinary progress update" do
    patch creative_path(@problem), params: { creative: { progress: 1 } }, as: :json
    assert_response :success

    get pdd_approval_creative_path(@deck), as: :json
    assert_equal 2, JSON.parse(response.body)["approved"]
  end

  test "a slide with an attachment can be approved and reopened" do
    Collavre::Current.set(user: @owner) do
      Collavre::Creative.create!(description: "screenshot.png", user: @owner, parent: @problem,
                                 data: { "kind" => Collavre::Creatives::AttachmentChild::TYPE })
    end

    get pdd_approval_creative_path(@deck), as: :json
    assert_equal false, JSON.parse(response.body).fetch("slides").fetch(@problem.id.to_s)

    patch creative_path(@problem), params: { creative: { progress: 1 } }, as: :json
    assert_response :success
    assert_equal 1.0, @problem.reload.progress

    patch creative_path(@problem), params: { creative: { description: "Revised slide" } }, as: :json
    assert_response :success
    assert_equal 0.0, @problem.reload.progress
  end

  test "readers see the state without the approve toggle and cannot approve" do
    reader = users(:two)
    Collavre::CreativeShare.create!(creative: @deck, user: reader, permission: :read, shared_by: @owner)
    sign_out
    sign_in_as(reader, password: "password")

    get pdd_approval_creative_path(@deck), as: :json
    assert_response :success
    assert_equal false, JSON.parse(response.body)["can_approve"]

    patch creative_path(@problem), params: { creative: { progress: 1 } }, as: :json
    assert_response :forbidden
    assert_equal 0.0, @problem.reload.progress
  end

  test "a linked container the reader cannot read hides its sub-slides, as in the slide view" do
    reader = users(:two)
    nested = nil
    Collavre::Current.set(user: @owner) do
      other = Collavre::Creative.create!(description: "Private deck", user: @owner, data: { "kind" => "deck" })
      grouped = Collavre::Creative.create!(description: "Grouped", user: @owner, parent: other)
      nested = Collavre::Creative.create!(description: "Nested", user: @owner, parent: grouped)
      Collavre::Creative.create!(user: @owner, parent: @deck, origin: grouped)
    end
    Collavre::CreativeShare.create!(creative: @deck, user: reader, permission: :read, shared_by: @owner)
    Collavre::CreativeShare.create!(creative: nested, user: reader, permission: :read, shared_by: @owner)
    sign_out
    sign_in_as(reader, password: "password")

    get pdd_approval_creative_path(@deck), as: :json

    json = JSON.parse(response.body)
    assert_equal 2, json["total"]
    assert_not_includes json["slides"].keys, nested.id.to_s
  end

  test "refuses unreadable creatives, creatives that are not decks and unknown ids" do
    get pdd_approval_creative_path(@problem), as: :json
    assert_response :not_found

    get pdd_approval_creative_path(id: 0), as: :json
    assert_response :not_found

    sign_out
    sign_in_as(users(:two), password: "password")
    get pdd_approval_creative_path(@deck), as: :json
    assert_response :forbidden
  end

  test "the slide view's toggle cannot approve a slide that has sub-slides" do
    Collavre::Creative.where(id: @detail.id).update_all(progress: 0.0)

    patch creative_url(@section, format: :json),
      params: { creative: { progress: 1 }, slide_approval: "1" }

    assert_response :conflict
    assert_equal I18n.t("collavre.pdd.approval.has_sub_slides"), JSON.parse(response.body)["error"]
    assert_equal 0.0, @detail.reload.progress

    patch creative_url(@problem, format: :json),
      params: { creative: { progress: 1 }, slide_approval: "1" }
    assert_response :success
    assert_equal 1.0, @problem.reload.progress
  end
end
