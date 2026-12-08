# frozen_string_literal: true

module Collavre
  module Pdd
    # A deck's approval state for the slide view. Each leaf slide's progress
    # is its approval (1 = approved, 0 = in review); slides with sub-slides
    # take their progress from those and are not approved on their own.
    class Approval
      def self.deck_for(creative)
        origin = creative.effective_origin(Set.new)
        return origin if origin.deck?

        origin.ancestors.where("data->>'kind' = ?", Creative::Deckable::DECK_KIND).first
      end

      def initialize(deck, user)
        @deck = deck
        @user = user
      end

      def as_json(*)
        slides = leaf_slides.to_h { |slide| [ slide.id, slide.completed? ] }
        { deck_id: @deck.id, approved: slides.values.count(true), total: slides.size, slides: slides,
          can_approve: @deck.has_permission?(@user, :write) }
      end

      private

      # Walks the deck the way the slide view does: a linked placement stands
      # for its origin, so it is keyed by its own id (the slide view's id) but
      # takes its type, progress and sub-slides from the origin. Like the slide
      # view, it stops at unreadable placements before expanding them.
      def leaf_slides
        leaves = []
        expanded = Set[@deck.id]
        level = readable(active_children([ @deck.id ]))
        until level.empty?
          origins = level.to_h { |node| [ node.id, node.effective_origin(Set.new) ] }
          parents = Creative.active.where(parent_id: origins.values.map(&:id)).distinct.pluck(:parent_id).to_set
          leaves.concat(level.select { |node| origins[node.id].slide? && !parents.include?(origins[node.id].id) })
          level = readable(active_children(parents.select { |id| expanded.add?(id) }))
        end
        leaves
      end

      def active_children(parent_ids)
        return [] if parent_ids.empty?

        Creative.active.where(parent_id: parent_ids).includes(:origin).to_a
      end

      def readable(slides)
        return slides if slides.empty?

        ids = Creatives::PermissionFilter.new(user: @user).readable_ids(slides.map(&:id), min_permission: :read).to_set
        slides.select { |slide| ids.include?(slide.id) }
      end
    end
  end
end
