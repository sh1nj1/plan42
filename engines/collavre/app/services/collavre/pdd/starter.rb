# frozen_string_literal: true

module Collavre
  module Pdd
    # Starts PPT Driven Development on a creative: makes it a deck (which
    # links the user's PDD template as a system context), posts a system
    # notice in its main chat topic, then posts the user's instruction there
    # so ordinary routing hands the deck to the agent.
    class Starter
      # Kinds that already are, or can never become, a deck.
      INELIGIBLE_KINDS = [ Creative::Deckable::DECK_KIND, Creative::Deckable::SLIDE_KIND,
                           "workflow_rule", "inbox", Template::KIND ].freeze

      Result = Struct.new(:success?, :error, :topic, keyword_init: true)

      def self.eligible?(creative)
        !creative.archived? && !INELIGIBLE_KINDS.include?(creative.effective_origin(Set.new).creative_type)
      end

      # +creative+ is the placement the user clicked; its origin becomes the deck.
      def initialize(creative, user)
        @placement = creative
        @deck = creative.effective_origin(Set.new)
        @user = user
      end

      def call
        return failure(I18n.t("collavre.pdd.already_started")) unless self.class.eligible?(@placement)

        error = convert_to_deck
        return failure(error) if error

        topic = @deck.main_topic(fallback_user: @user)
        post_messages(topic)
        Result.new(success?: true, topic: topic)
      end

      private

      # Locks and reloads the origin before changing its JSON data, like every
      # other type change (docs/creative_types.md).
      def convert_to_deck
        @deck.with_lock do
          next I18n.t("collavre.pdd.already_started") unless self.class.eligible?(@deck)

          @deck.creative_type = Creative::Deckable::DECK_KIND
          @deck.creative_type_placement = @placement
          @deck.save ? nil : @deck.errors.full_messages.to_sentence
        end
      end

      def post_messages(topic)
        @deck.comments.create!(content: I18n.t("collavre.pdd.system_message"), user: nil,
                               topic: topic, skip_default_user: true)
        template_path = Engine.routes.url_helpers.creative_path(Template.for(@deck.pdd_template_owner(@user)))
        @deck.comments.create!(content: I18n.t("collavre.pdd.instruction", template_path: template_path),
                               user: @user, topic: topic)
      end

      def failure(error)
        Result.new(success?: false, error: error)
      end
    end
  end
end
