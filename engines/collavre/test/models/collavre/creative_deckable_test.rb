# frozen_string_literal: true

require "test_helper"

module Collavre
  class CreativeDeckableTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      Current.user = @user
      @deck = Creative.create!(description: "Deck", user: @user, data: { "kind" => "deck" })
    end

    teardown { Current.reset }

    test "untyped creatives under a deck and under its slides become slides" do
      slide = Creative.create!(description: "Problem", user: @user, parent: @deck)
      detail = Creative.create!(description: "Detail", user: @user, parent: slide)

      assert slide.slide?
      assert detail.slide?
      assert_equal "slide", detail.reload.creative_type
    end

    test "explicit types, linked creatives and creatives outside decks keep their type" do
      rule_host = Creative.create!(description: "Notes", user: @user, parent: @deck, data: { "kind" => "plan" })
      plain = Creative.create!(description: "Plain", user: @user)
      linked = Creative.create!(user: @user, parent: @deck, origin: plain)
      loose_slide = Creative.create!(description: "Loose", user: @user, data: { "kind" => "slide" })
      under_loose = Creative.create!(description: "Under loose", user: @user, parent: loose_slide)
      under_plain = Creative.create!(description: "Under plain", user: @user, parent: plain)

      assert_equal "plan", rule_host.creative_type
      assert_equal "", linked.creative_type
      assert_equal "", under_loose.creative_type
      assert_equal "", under_plain.creative_type
    end

    test "a slide placed under a linked deck becomes a slide" do
      placement = Creative.create!(user: @user, origin: @deck)
      slide = Creative.create!(description: "Problem", user: @user, parent: placement)

      assert slide.slide?
    end

    test "becoming a deck links the current user's PDD template as a system context" do
      template = Pdd::Template.find(@user)

      assert_equal [ template.id ], @deck.system_context_ids
      assert @deck.deck?
      assert_equal "pdd_template", template.creative_type
    end

    test "a type change to deck registers the template once" do
      creative = Creative.create!(description: "Idea", user: @user)
      creative.update!(creative_type: "deck")
      template_id = Pdd::Template.find(@user).id
      assert_equal [ template_id ], creative.reload.system_context_ids

      creative.update!(description: "Renamed idea")
      creative.update!(creative_type: "")
      creative.update!(creative_type: "deck")
      assert_equal [ template_id ], creative.reload.system_context_ids
    end

    test "edits of an existing deck leave its system contexts alone" do
      @deck.update!(data: @deck.data.merge("system_context_ids" => []))
      @deck.update!(description: "Renamed deck")

      assert_empty @deck.reload.system_context_ids
    end

    test "without a human current user the deck owner's template is used" do
      owner = users(:two)
      [ nil, users(:ai_bot) ].each do |actor|
        Current.user = actor
        deck = Creative.create!(description: "Owned deck", user: owner, data: { "kind" => "deck" })
        assert_equal [ Pdd::Template.find(owner).id ], deck.system_context_ids
      end
    end

    test "a writer who is not an admin gets the owner's template, an admin brings their own" do
      owner = users(:two)
      creative = Creative.create!(description: "Shared idea", user: owner)
      CreativeShare.create!(creative: creative, user: @user, permission: :write)

      creative.update!(creative_type: "deck")
      assert_equal [ Pdd::Template.find(owner).id ], creative.reload.system_context_ids

      other = Creative.create!(description: "Admin idea", user: owner)
      CreativeShare.create!(creative: other, user: @user, permission: :admin)
      other.update!(creative_type: "deck")
      assert_equal [ Pdd::Template.find(@user).id ], other.reload.system_context_ids
    end
  end
end
