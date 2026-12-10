# frozen_string_literal: true

require "test_helper"

module Collavre
  class CreativeSystemContextTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      Current.user = @user
      @guide = Creative.create!(description: "Guide", user: @user)
      @notes = Creative.create!(description: "Notes", user: @user)
      @spec = Creative.create!(description: "Spec", user: @user)
      @deck = Creative.create!(description: "Deck", user: @user)
      @slide = Creative.create!(description: "Slide", user: @user, parent: @deck)
    end

    teardown { Current.reset }

    test "system context readers normalize IDs and ignore non-object metadata" do
      @deck.update!(data: { "system_context_ids" => [ @guide.id.to_s, "x", -1, @guide.id ], "context_ids" => [ @notes.id, @guide.id ] })

      assert_equal [ @guide.id ], @deck.system_context_ids
      assert_equal [ @guide.id, @notes.id ], @deck.linked_context_ids

      Creative.where(id: @deck.id).update_all([ "data = ?", [ 1 ].to_json ])
      assert_empty @deck.reload.system_context_ids
    end

    test "remove_system_context drops only a context this creative registers" do
      @deck.update!(data: { "system_context_ids" => [ @guide.id, @spec.id ], "disabled_context_ids" => [ @guide.id, @notes.id ] })

      assert_not @slide.remove_system_context(@guide.id)
      assert_not @deck.remove_system_context(@notes.id)
      assert @deck.remove_system_context(@guide.id)

      @deck.reload
      assert_equal [ @spec.id ], @deck.system_context_ids
      assert_equal [ @notes.id ], @deck.disabled_context_ids
    end

    test "remove_system_context keeps the off state while the context stays linked" do
      @deck.update!(data: { "system_context_ids" => [ @guide.id ] })
      @slide.update!(data: { "system_context_ids" => [ @guide.id ], "disabled_context_ids" => [ @guide.id ] })
      @notes.update!(data: { "system_context_ids" => [ @spec.id ], "context_ids" => [ @spec.id ], "disabled_context_ids" => [ @spec.id ] })

      assert @slide.remove_system_context(@guide.id)
      assert @notes.remove_system_context(@spec.id)

      assert_equal [ @guide.id ], @slide.reload.disabled_context_ids
      assert_equal [ @guide.id ], @slide.ordered_context_ids
      assert_equal [ @spec.id ], @notes.reload.disabled_context_ids
      assert_equal [ @spec.id ], @notes.ordered_context_ids
    end

    test "system contexts are inherited outermost first" do
      @deck.update!(data: { "system_context_ids" => [ @guide.id ] })
      @slide.update!(data: { "system_context_ids" => [ @spec.id, @guide.id ] })

      assert_equal [ @guide.id, @spec.id ], @slide.effective_system_context_ids
      assert_includes @slide.effective_context_ids, @guide.id
      assert_includes @slide.context_creatives, @guide
    end

    test "system contexts come before user-arranged contexts and are order-locked" do
      @deck.update!(data: { "context_ids" => [ @notes.id, @spec.id ], "context_order" => [ @spec.id, @notes.id ],
                            "system_context_ids" => [ @guide.id ] })

      assert_equal [ @guide.id, @spec.id, @notes.id ], @deck.ordered_context_ids
      assert_equal [ @guide.id ], @deck.inherited_ordered_context_ids
      assert_equal [ @guide.id, @spec.id, @notes.id ], @slide.ordered_context_ids
      assert_equal [ @guide.id, @spec.id, @notes.id ], @slide.inherited_ordered_context_ids
    end

    test "a system context that is also a user context is listed once, first" do
      @deck.update!(data: { "context_ids" => [ @notes.id, @guide.id ], "system_context_ids" => [ @guide.id ] })

      assert_equal [ @guide.id, @notes.id ], @slide.ordered_context_ids
    end

    test "a creative never lists itself as a system context" do
      @deck.update!(data: { "system_context_ids" => [ @deck.id, @guide.id ] })

      assert_equal [ @guide.id ], @deck.ordered_context_ids
      @deck.add_system_context_id(@deck.id)
      assert_not @deck.changed?
    end

    test "add_system_context_id appends once without saving" do
      @deck.update!(data: { "kind" => "plan" })

      @deck.add_system_context_id(@guide.id)
      @deck.add_system_context_id(@guide.id)

      assert_equal({ "kind" => "plan", "system_context_ids" => [ @guide.id ] }, @deck.data)
      assert @deck.changed?
      assert_nil @deck.reload.data["system_context_ids"]
    end

    test "add_system_context_id replaces non-object metadata" do
      Creative.where(id: @deck.id).update_all([ "data = ?", [ 1 ].to_json ])
      @deck.reload.add_system_context_id(@guide.id)

      assert_equal({ "system_context_ids" => [ @guide.id ] }, @deck.data)
    end

    test "context settings cannot remove or reorder system contexts" do
      @deck.update!(data: { "context_ids" => [ @notes.id ], "system_context_ids" => [ @guide.id ] })

      @slide.update_context_settings(context_ids: [ @guide.id, @spec.id ], context_order: [ @spec.id, @notes.id, @guide.id ])
      assert_equal [ @spec.id ], @slide.reload.context_ids
      assert_equal [ @spec.id, @notes.id ], @slide.context_order
      assert_equal [ @guide.id, @spec.id, @notes.id ], @slide.ordered_context_ids

      @deck.update_context_settings(context_ids: [], context_order: [ @guide.id ])
      assert_equal [ @guide.id ], @deck.reload.system_context_ids
      assert_equal [ @guide.id ], @deck.ordered_context_ids
      assert_empty @deck.context_order
    end

    test "system contexts can be disabled and re-enabled" do
      @deck.update!(data: { "system_context_ids" => [ @guide.id ] })

      @slide.update_context_settings(disabled_context_ids: [ @guide.id ])
      assert_equal [ @guide.id ], @slide.reload.effective_disabled_context_ids
      assert_equal [ @guide.id ], @slide.ordered_context_ids

      @slide.update_context_settings(disabled_context_ids: [])
      assert_empty @slide.reload.effective_disabled_context_ids
    end

    test "metadata edits keep system contexts" do
      assert_includes Creative.reserved_metadata_keys, "system_context_ids"
    end
  end
end
