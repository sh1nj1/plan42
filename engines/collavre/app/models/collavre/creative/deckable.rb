# frozen_string_literal: true

module Collavre
  class Creative < ApplicationRecord
    # PPT Driven Development (docs/features/pdd.md): a creative of kind
    # `deck` is reviewed slide by slide, and every untyped creative created
    # under it (or under one of its slides) becomes a `slide`. A creative that
    # becomes a deck gets the PDD template as a system context.
    module Deckable
      extend ActiveSupport::Concern

      DECK_KIND = "deck"
      SLIDE_KIND = "slide"

      included do
        before_save :register_pdd_template, if: :becoming_deck?
        before_create :assign_slide_kind
      end

      def deck?
        creative_type == DECK_KIND
      end

      def slide?
        creative_type == SLIDE_KIND
      end

      # Whose PDD template the deck links. Its workflow rules run as the deck
      # owner, so only someone who may change the deck's contexts (admin, like
      # CreativesController#update_contexts) brings their own; everyone else,
      # including agents and jobs, gets the owner's template.
      def pdd_template_owner(actor = Current.user)
        return user if actor.nil? || actor.ai_user? || !has_permission?(actor, :admin)

        actor
      end

      private

      def becoming_deck?
        return false unless deck? && will_save_change_to_data?

        previous = data_in_database
        !previous.is_a?(Hash) || previous["kind"] != DECK_KIND
      end

      def register_pdd_template
        owner = pdd_template_owner
        add_system_context_id(Pdd::Template.for(owner).id) if owner
      end

      # Linked creatives take their origin's type, and an explicit type wins.
      def assign_slide_kind
        return if origin_id.present? || creative_type.present? || !under_deck?

        self.data = (data.is_a?(Hash) ? data : {}).merge("kind" => SLIDE_KIND)
      end

      def under_deck?
        container = parent&.effective_origin(Set.new)
        return false unless container
        return true if container.deck?

        container.slide? && parent.ancestors.where("data->>'kind' = ?", DECK_KIND).exists?
      end
    end
  end
end
