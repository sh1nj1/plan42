# frozen_string_literal: true

module Collavre
  # Tells slide views of a deck that a slide's approval changed; each viewer
  # then reloads the approval state it may read (Pdd::Approval).
  class PddApprovalChannel < ApplicationCable::Channel
    def subscribed
      deck = Creative.find_by(id: params[:deck_id])&.effective_origin(Set.new)
      return reject unless current_user && deck&.deck? && deck.has_permission?(current_user, :read)

      stream_for deck
    end
  end
end
