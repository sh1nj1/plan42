module Collavre
  class UserThemesController < ApplicationController
    def index
      prepare_theme_form
    end

    def create
      description = params[:description]
      if description.blank?
        @error = t("collavre.themes.alerts.description_empty")
        prepare_theme_form
        render :index
        return
      end

      variables = AutoThemeGenerator.new(requester: Current.user).generate(description)

      if variables.empty?
        @error = t("collavre.themes.alerts.generation_failed")
        prepare_theme_form
        render :index
        return
      end

      # Generate a name from description or use first few words
      name = description.truncate(30)

      @theme = Current.user.user_themes.build(name: name, variables: variables)

      if @theme.save
        redirect_to user_themes_path, notice: t("collavre.themes.alerts.success")
      else
        redirect_to user_themes_path, alert: t("collavre.themes.alerts.save_failed")
      end
    end

    def destroy
      @theme = Current.user.user_themes.find(params[:id])
      @theme.destroy
      if Current.user.theme == @theme.id.to_s
        Current.user.update(theme: "light")
      end
      redirect_to user_themes_path, notice: t("collavre.themes.alerts.deleted")
    end

    def apply
      @theme = Current.user.user_themes.find(params[:id])
      if Current.user.update(theme: @theme.id.to_s)
        redirect_to user_themes_path, notice: t("collavre.themes.alerts.applied")
      else
        redirect_to user_themes_path, alert: t("collavre.themes.alerts.apply_failed", errors: Current.user.errors.full_messages.join(", "))
      end
    end

    def preview_import
      @shared_theme = find_shared_theme
      redirect_to user_themes_path, alert: t("collavre.themes.share.invalid_link") unless @shared_theme
    end

    def import
      shared_theme = find_shared_theme
      return redirect_to(user_themes_path, alert: t("collavre.themes.share.invalid_link")) unless shared_theme

      theme = Current.user.user_themes.create!(name: shared_theme.name, variables: shared_theme.safe_variables)
      return redirect_to(user_themes_path, notice: t("collavre.themes.share.imported")) if params[:apply].blank?

      if Current.user.update(theme: theme.id.to_s)
        redirect_to user_themes_path, notice: t("collavre.themes.share.imported_and_applied")
      else
        redirect_to user_themes_path, alert: t("collavre.themes.share.imported_but_apply_failed",
                                               errors: Current.user.errors.full_messages.join(", "))
      end
    end

    private

    def find_shared_theme
      UserTheme.find_signed(params[:token], purpose: UserTheme::SHARE_PURPOSE)
    end

    def prepare_theme_form
      @themes = Current.user.user_themes.order(created_at: :desc)
      @new_theme = UserTheme.new
    end
  end
end
