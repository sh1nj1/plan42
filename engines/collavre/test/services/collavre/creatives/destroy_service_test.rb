# frozen_string_literal: true

require "test_helper"

module Collavre
  module Creatives
    class DestroyServiceTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @root = Creative.create!(description: "Root", user: @user)
        @target = Creative.create!(description: "Target", user: @user, parent: @root)
        @child = Creative.create!(description: "Child", user: @user, parent: @target)
      end

      test "deletes descendants when requested" do
        grandchild = Creative.create!(description: "Grandchild", user: @user, parent: @child)

        DestroyService.new(creative: @target, user: @user, delete_with_children: true).call

        assert_not Creative.exists?(@target.id)
        assert_not Creative.exists?(@child.id)
        assert_not Creative.exists?(grandchild.id)
      end

      test "deleting an original cascades through intact linked chains in both modes" do
        [ false, true ].each do |with_children|
          original = Creative.create!(user: @user, description: "Original")
          link = Creative.create!(user: users(:two), origin: original)
          downstream = Creative.create!(user: @user, origin: link)
          tail = Creative.create!(user: users(:two), origin: downstream)
          original.linked_creatives.load

          DestroyService.new(creative: original, user: @user, delete_with_children: with_children).call

          [ original, link, downstream, tail ].each do |creative|
            assert_not Creative.exists?(creative.id)
          end
        end
      end

      test "returns every destroyed id, cascaded links included, and not the preserved ones" do
        link = Creative.create!(user: @user, origin: @target)
        child_link = Creative.create!(user: @user, origin: @child)
        downstream = Creative.create!(user: @user, origin: link)

        ids = DestroyService.new(creative: @target, user: @user, delete_with_children: true).call
        assert_equal [ @target, @child, link, child_link, downstream ].map(&:id).sort, ids.sort

        survivor = Creative.create!(user: @user, parent: @root, description: "Survivor")
        shell = Creative.create!(user: @user, parent: @root, origin: survivor)
        kept = Creative.create!(user: @user, origin: shell)
        assert_equal [ shell.id ], DestroyService.new(creative: shell, user: @user).call
        assert Creative.exists?(kept.id)
      end

      test "reparents children by default" do
        DestroyService.new(creative: @target, user: @user).call

        assert_not Creative.exists?(@target.id)
        assert_equal @root, @child.reload.parent
      end

      test "does not cascade into the origin tree of a linked creative" do
        link = Creative.create!(user: @user, parent: @root, origin: @target)
        nested_link = Creative.create!(user: @user, parent: @child, origin: @root)

        DestroyService.new(creative: link, user: @user, delete_with_children: true).call

        assert_not Creative.exists?(link.id)
        assert Creative.exists?(@target.id)
        assert Creative.exists?(@child.id)
        assert Creative.exists?(nested_link.id)
      end

      test "removing an owned intermediate link preserves downstream links for both deletion modes" do
        viewer = users(:two)
        [ false, true ].each do |with_children|
          link = Creative.create!(user: viewer, origin: @target)
          downstream = Creative.create!(user: @user, origin: link, parent: @root)
          tail = Creative.create!(user: viewer, origin: downstream)
          link.linked_creatives.load

          assert link.destroyable_by?(viewer)
          assert_not @target.destroyable_by?(viewer)
          DestroyService.new(creative: link, user: viewer, delete_with_children: with_children).call

          assert_not Creative.exists?(link.id)
          assert_equal @target.id, downstream.reload.origin_id
          assert_equal @user.id, downstream.user_id
          assert_equal @root.id, downstream.parent_id
          assert_equal downstream.id, tail.reload.origin_id
          assert_equal @target, tail.effective_origin
          assert Creative.exists?(@child.id)
          assert_not downstream.destroyable_by?(viewer)
        end
      end

      test "does not cascade through linked descendants into their origin" do
        other = Creative.create!(description: "Other", user: @user)
        other_child = Creative.create!(description: "Other child", user: @user, parent: other)
        link = Creative.create!(user: @user, parent: @child, origin: other)

        downstream = Creative.create!(user: users(:two), origin: link)

        DestroyService.new(creative: @target, user: @user, delete_with_children: true).call

        assert_equal other.id, downstream.reload.origin_id
        assert_not Creative.exists?(link.id)
        assert Creative.exists?(other.id)
        assert Creative.exists?(other_child.id)
      end
    end
  end
end
