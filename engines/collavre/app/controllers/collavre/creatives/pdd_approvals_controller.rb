# frozen_string_literal: true

module Collavre
  module Creatives
    # The deck's approval state behind the slide view's Approve toggle
    # (Pdd::Approval). Approving a slide is an ordinary progress update.
    class PddApprovalsController < ApplicationController
      def show
        creative = Creative.find_by(id: params[:id])
        return head :not_found unless creative
        return render json: { error: t("collavre.creatives.errors.no_permission") }, status: :forbidden unless creative.has_permission?(Current.user, :read)

        deck = creative.effective_origin(Set.new)
        return head :not_found unless deck.deck?

        render json: Pdd::Approval.new(deck, Current.user).as_json
      end
    end
  end
end
