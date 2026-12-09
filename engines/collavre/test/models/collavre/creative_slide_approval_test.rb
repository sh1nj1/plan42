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

    test "approval changes reach decks that show the slide through a linked slide or section" do
      section = Creative.create!(description: "Section", user: @user, parent: @deck)
      detail = Creative.create!(description: "Detail", user: @user, parent: section)
      slide = Creative.create!(description: "Slide", user: @user, parent: @deck)
      by_slide = Creative.create!(description: "Other", user: @user, data: { "kind" => "deck" })
      by_section = Creative.create!(description: "Third", user: @user, data: { "kind" => "deck" })
      Creative.create!(user: @user, parent: by_slide, origin: slide)
      Creative.create!(user: @user, parent: by_section, origin: section)

      assert_broadcast_on(PddApprovalChannel.broadcasting_for(@deck), { approval_changed: true }) do
        assert_broadcast_on(PddApprovalChannel.broadcasting_for(by_slide), { approval_changed: true }) do
          slide.update!(progress: 1.0)
        end
      end
      assert_broadcast_on(PddApprovalChannel.broadcasting_for(by_section), { approval_changed: true }) do
        detail.update!(progress: 1.0)
      end
      assert_equal [ @deck.id, by_slide.id ].sort, Pdd::Approval.decks_for(slide).map(&:id).sort
    end

    test "completing a subtree in bulk is announced to every deck showing it" do
      Creative.create!(description: "Slide", user: @user, parent: @deck)
      linked_section = Creative.create!(description: "Section", user: @user, parent: @deck)
      Creative.create!(description: "Detail", user: @user, parent: linked_section)
      other = Creative.create!(description: "Other", user: @user, data: { "kind" => "deck" })
      Creative.create!(user: @user, parent: other, origin: linked_section)
      folder = Creative.create!(description: "Folder", user: @user)
      @deck.update!(parent: folder)

      assert_broadcast_on(PddApprovalChannel.broadcasting_for(@deck), { approval_changed: true }) do
        assert_broadcast_on(PddApprovalChannel.broadcasting_for(other), { approval_changed: true }) do
          folder.complete_self_and_descendants!
        end
      end
      assert_equal 1.0, linked_section.reload.progress
    end

    test "changes to which slides are leaves are announced too" do
      slide = Creative.create!(description: "Slide", user: @user, parent: @deck)
      other = Creative.create!(description: "Other", user: @user, data: { "kind" => "deck" })
      stream = PddApprovalChannel.broadcasting_for(@deck)
      other_stream = PddApprovalChannel.broadcasting_for(other)

      sub = nil
      assert_broadcast_on(stream, { approval_changed: true }) do
        sub = Creative.create!(description: "Sub", user: @user, parent: slide)
      end
      assert_broadcast_on(stream, { approval_changed: true }) { sub.update!(archived_at: Time.current) }
      assert_broadcast_on(stream, { approval_changed: true }) do
        assert_broadcast_on(other_stream, { approval_changed: true }) { sub.update!(parent: other, archived_at: nil) }
      end
      assert_broadcast_on(other_stream, { approval_changed: true }) { sub.destroy! }
    end

    test "completing a folder in bulk raises the completion event of a deck inside it" do
      folder = Creative.create!(description: "Folder", user: @user)
      @deck.update!(parent: folder)
      Creative.create!(description: "Slide", user: @user, parent: @deck)
      done = Creative.create!(description: "Done", user: @user, parent: folder, data: { "kind" => "deck" })
      Creative.create!(description: "Approved", user: @user, parent: done, progress: 1.0)

      enqueued = []
      CreativeCompletedJob.stub(:perform_later, ->(id) { enqueued << id }) do
        folder.complete_self_and_descendants!
        folder.complete_self_and_descendants!
      end
      assert_equal [ @deck.id ], enqueued
    end

    test "adding, moving, archiving and removing a linked slide or section is announced" do
      slide = Creative.create!(description: "Slide", user: @user, data: { "kind" => "slide" })
      section = Creative.create!(description: "Section", user: @user, data: { "kind" => "slide" })
      Creative.create!(description: "Detail", user: @user, parent: section)
      other = Creative.create!(description: "Other", user: @user, data: { "kind" => "deck" })
      stream = PddApprovalChannel.broadcasting_for(@deck)
      other_stream = PddApprovalChannel.broadcasting_for(other)

      link = nil
      assert_broadcast_on(stream, { approval_changed: true }) do
        link = Creative.create!(user: @user, parent: @deck, origin: slide)
      end
      assert_broadcast_on(stream, { approval_changed: true }) do
        assert_broadcast_on(other_stream, { approval_changed: true }) { link.update!(parent: other) }
      end
      assert_broadcast_on(other_stream, { approval_changed: true }) { link.update!(archived_at: Time.current) }
      assert_broadcast_on(other_stream, { approval_changed: true }) { link.destroy! }
      assert_broadcast_on(stream, { approval_changed: true }) do
        Creative.create!(user: @user, parent: @deck, origin: section)
      end
    end

    test "archiving and restoring slides in bulk is announced to every deck showing them" do
      slide = Creative.create!(description: "Slide", user: @user, parent: @deck)
      Creative.create!(description: "Sub", user: @user, parent: slide)
      other = Creative.create!(description: "Other", user: @user, data: { "kind" => "deck" })
      link = Creative.create!(user: @user, parent: other, origin: slide)
      streams = [ @deck, other ].map { |deck| PddApprovalChannel.broadcasting_for(deck) }

      assert_broadcast_on(streams[0], { approval_changed: true }) do
        assert_broadcast_on(streams[1], { approval_changed: true }) { slide.archive! }
      end
      assert slide.reload.archived?
      assert link.reload.archived?
      assert_broadcast_on(streams[0], { approval_changed: true }) do
        assert_broadcast_on(streams[1], { approval_changed: true }) { slide.unarchive! }
      end
      assert_not slide.reload.archived?
    end

    test "a slide outside any deck announces nothing" do
      loose = Creative.create!(description: "Loose", user: @user, data: { "kind" => "slide" })

      assert_nothing_raised { loose.update!(progress: 1.0) }
      assert_empty Pdd::Approval.decks_for(loose)
    end
  end
end
