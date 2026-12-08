module Collavre
  # Restarts a mission group for the current user: onboarding from the profile,
  # or a follow-up guide such as "Register my PC agent" from its feature card.
  class OnboardingReplaysController < ApplicationController
    def create
      group = params[:group].present? ? Notices::OnboardingReplay.group_named(params[:group]) : :onboarding
      return head(:not_found) unless group

      Notices::OnboardingReplay.call(Current.user, group: group)
      missions = Notices::OnboardingReplay.missions(group)
      Notices::Tracker.broadcast(Current.user, changed: missions.map(&:key))
      redirect_to destination(group, missions), status: :see_other, notice: replay_message(group)
    end

    private

    # Onboarding starts from the creatives list; a follow-up guide opens the
    # page for its first step the user can see.
    def destination(group, missions)
      first = missions.find { |notice| notice.visible_to?(Current.user) } unless group == :onboarding
      first&.cta_path(self, Current.user) || creatives_path
    end

    def replay_message(group)
      t("collavre.notices.replay.started.#{group}", default: t("collavre.notices.replay.restarted"))
    end
  end
end
