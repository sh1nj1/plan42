# frozen_string_literal: true

module Collavre
  module AgentGatewaysHelper
    def tunnel_status_text(gateway)
      scope = "collavre.agent_gateways.tunnel.status"
      if gateway.tunnel_connected?
        t("#{scope}.connected", client: gateway.tunnel_client_name.presence || "-",
                                time: time_ago_in_words(gateway.tunnel_last_seen_at))
      elsif gateway.tunnel_registered?
        last_seen = gateway.tunnel_last_seen_at ? time_ago_in_words(gateway.tunnel_last_seen_at) : "-"
        t("#{scope}.disconnected", time: last_seen)
      elsif gateway.tunnel_registration_pending?
        t("#{scope}.awaiting_registration")
      else
        t("#{scope}.unregistered")
      end
    end
  end
end
