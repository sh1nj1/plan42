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

      def leaf_slides
        slides = @deck.descendants.active.where("data->>'kind' = ?", Creative::Deckable::SLIDE_KIND).to_a
        ids = slides.map(&:id)
        parents = Creative.active.where(parent_id: ids).distinct.pluck(:parent_id).to_set
        readable = Creatives::PermissionFilter.new(user: @user).readable_ids(ids, min_permission: :read).to_set
        slides.select { |slide| readable.include?(slide.id) && !parents.include?(slide.id) }
      end
    end
  end
end
