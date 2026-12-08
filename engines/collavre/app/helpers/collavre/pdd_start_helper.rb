# frozen_string_literal: true

module Collavre
  # The "PDD" button rendered right after a creative's chat button
  # (docs/features/pdd.md). Writers see it on creatives that can become a deck.
  module PddStartHelper
    def render_pdd_start_action(creative, can_write)
      return safe_join([]) unless can_write && Pdd::Starter.eligible?(creative)

      button_tag(t("collavre.pdd.start_button"),
        type: "button", class: "pdd-start-btn creative-action-btn",
        title: t("collavre.pdd.start_title"), aria: { label: t("collavre.pdd.start_title") },
        data: { controller: "creatives--pdd-start", action: "creatives--pdd-start#start",
                creatives__pdd_start_url_value: collavre.pdd_start_creative_path(creative),
                creatives__pdd_start_error_value: t("collavre.pdd.start_failed") })
    end
  end
end
