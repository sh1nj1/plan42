# frozen_string_literal: true

module Collavre
  module Creatives
    # The "PDD" button next to a creative's chat button (Pdd::Starter).
    # Changing the type needs write access to the placement and its origin.
    class PddStartsController < ApplicationController
      def create
        creative = Creative.find_by(id: params[:id])
        return head :not_found unless creative
        return render_error(t("collavre.creatives.errors.no_permission"), :forbidden) unless writable?(creative)

        result = Pdd::Starter.new(creative, Current.user).call
        return render_error(result.error, :unprocessable_entity) unless result.success?

        render json: { creative_id: creative.id, topic_id: result.topic.id }
      end

      private

      def writable?(creative)
        creative.has_permission?(Current.user, :write) &&
          creative.effective_origin(Set.new).has_permission?(Current.user, :write)
      end

      def render_error(message, status)
        render json: { error: message }, status: status
      end
    end
  end
end
