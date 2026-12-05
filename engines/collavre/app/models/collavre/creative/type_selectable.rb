# frozen_string_literal: true

module Collavre
  class Creative
    module TypeSelectable
      extend ActiveSupport::Concern

      included do
        attr_writer :creative_type
        attr_accessor :creative_type_placement
        validate :validate_creative_type, if: -> { instance_variable_defined?(:@creative_type) }
      end

      def creative_type
        data.is_a?(Hash) ? data.fetch("kind", "") : ""
      end

      # Linked creatives take their origin's type.
      def counts_toward_progress?
        CreativeTypes.counts_toward_progress?(effective_origin(Set.new).creative_type)
      end

      # A save or destroy can only move the parent's rollup if this creative
      # counts toward it, or did until this save (it has just become a rule).
      def affects_parent_progress?
        return true if counts_toward_progress?
        return false if destroyed? || previously_new_record? || !saved_change_to_data?

        previous = saved_change_to_data.first
        CreativeTypes.counts_toward_progress?(previous.is_a?(Hash) ? previous["kind"] : nil)
      end

      private

      def validate_creative_type
        Creatives::TypeTransition.new(self, @creative_type, Current.user, placement: creative_type_placement).apply
      end
    end
  end
end
