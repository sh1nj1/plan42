# frozen_string_literal: true

module Collavre
  module Creatives
    # The remove button of a system context chip in the chat context bar.
    # System contexts are registered by features such as PDD; a person (not an
    # agent) with write access may take one off the creative that registered it.
    class SystemContextsController < ApplicationController
      def destroy
        creative = Creative.find_by(id: params[:id])&.effective_origin(Set.new)
        return head :not_found unless creative
        unless ContextList.system_context_remover?(creative, Current.user)
          return render json: { error: t("collavre.creatives.errors.no_permission") }, status: :forbidden
        end
        return head :not_found unless creative.remove_system_context(params[:context_id].to_i)

        head :no_content
      end
    end
  end
end
