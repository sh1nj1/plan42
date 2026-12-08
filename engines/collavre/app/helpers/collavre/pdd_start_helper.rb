# frozen_string_literal: true

module Collavre
  # The "PDD" button in the slide view's controls, right after the chat button
  # (docs/features/pdd.md). The creative list gets no PDD button. Writers see it
  # on creatives that can become a deck.
  module PddStartHelper
    def render_pdd_start_action(creative, can_write)
      return safe_join([]) unless can_write && Pdd::Starter.eligible?(creative)

      button_tag(t("collavre.pdd.start_button"),
        type: "button", id: "slide-pdd-start",
        title: t("collavre.pdd.start_title"), aria: { label: t("collavre.pdd.start_title") },
        data: { controller: "creatives--pdd-start", action: "creatives--pdd-start#start",
                creatives__pdd_start_url_value: collavre.pdd_start_creative_path(creative),
                creatives__pdd_start_error_value: t("collavre.pdd.start_failed") })
    end
  end
end
