# frozen_string_literal: true

module Collavre
  module CreativeDestroyable
    extend ActiveSupport::Concern

    def destroy
      parent = @creative.parent
      unless @creative.destroyable_by?(Current.user)
        redirect_to @creative, alert: t("collavre.creatives.errors.no_permission") and return
      end
      destroyed_ids = Creatives::DestroyService.new(
        creative: @creative,
        user: Current.user,
        delete_with_children: params[:delete_with_children].present?
      ).call
      respond_to do |format|
        format.html do
          # Only a confirmed delete reaches the page, so the sidebar never drops a live node.
          flash[:destroyed_creative_ids] = destroyed_ids
          redirect_to destroy_redirect_path(parent), status: :see_other
        end
        format.json do
          response.set_header("X-Destroyed-Creative-Ids", destroyed_ids.join(","))
          head :no_content
        end
      end
    end

    private

    def destroy_redirect_path(parent)
      parent_id = parent.id if parent&.has_permission?(Current.user, :read)
      creatives_path(id: parent_id)
    end
  end
end
