# frozen_string_literal: true

require "test_helper"

module Collavre
  class CreativeSlideApprovalTest < ActiveSupport::TestCase
    include ActionCable::TestHelper

    setup do
      @user = users(:one)
      Current.user = @user
      @deck = Creative.create!(description: "Deck", user: @user, data: { "kind" => "deck" })
    end

    teardown { Current.reset }

    test "editing an approved slide sends it back to review" do
      slide = Creative.create!(description: "Problem", user: @user, parent: @deck)
      slide.update!(progress: 1.0)

      slide.update!(description: "Problem, revised")

      assert_equal 0.0, slide.reload.progress
      assert_equal 0.0, @deck.reload.progress
    end

    test "the sync rule's description-only edit through the update tool reopens an approved slide" do
      slide = Creative.create!(description: "Problem", user: @user, parent: @deck)
      slide.update!(progress: 1.0)

      result = Tools::CreativeUpdateService.new.call(id: slide.id, description: "Problem, as built")

      assert_nil result[:error]
      assert_equal 0.0, slide.reload.progress
    end

    test "an edit that also sets the progress, an unchanged body and other kinds keep their progress" do
      slide = Creative.create!(description: "Problem", user: @user, parent: @deck)
      slide.update!(progress: 1.0)
      slide.update!(description: "Problem, revised", progress: 1.0)
      slide.update!(sequence: 3)
      assert_equal 1.0, slide.reload.progress

      plain = Creative.create!(description: "Plain", user: @user, progress: 1.0)
      plain.update!(description: "Plain, revised")
      assert_equal 1.0, plain.reload.progress
    end

    test "a slide with sub-slides keeps its rolled-up progress when edited" do
      section = Creative.create!(description: "Section", user: @user, parent: @deck)
      Creative.create!(description: "Detail", user: @user, parent: section, progress: 1.0)
      assert_equal 1.0, section.reload.progress

      section.update!(description: "Section, revised")

      assert_equal 1.0, section.reload.progress
    end

    test "approval changes of slides are announced to the deck's slide views" do
      section = Creative.create!(description: "Section", user: @user, parent: @deck)
      detail = Creative.create!(description: "Detail", user: @user, parent: section)
      stream = PddApprovalChannel.broadcasting_for(@deck)

      assert_broadcast_on(stream, { approval_changed: true }) { detail.update!(progress: 1.0) }
      assert_no_broadcasts(stream) { detail.update!(sequence: 5) }
      assert_no_broadcasts(stream) { @deck.update!(description: "Deck, renamed") }
    end

    test "a slide outside any deck announces nothing" do
      loose = Creative.create!(description: "Loose", user: @user, data: { "kind" => "slide" })

      assert_nothing_raised { loose.update!(progress: 1.0) }
      assert_nil Pdd::Approval.deck_for(loose)
    end
  end
end
