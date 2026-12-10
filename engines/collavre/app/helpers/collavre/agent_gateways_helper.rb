# frozen_string_literal: true

module Collavre
  module AgentGatewaysHelper
    # Product names for the runtime manifest's fixed tool allowlist.
    RUNTIME_TOOL_NAMES = {
      "xcode" => "Xcode", "git" => "Git", "node" => "Node.js", "python" => "Python", "ruby" => "Ruby",
      "docker" => "Docker", "swift" => "Swift", "java" => "Java", "go" => "Go", "rust" => "Rust"
    }.freeze

    def runtime_tool_name(tool)
      RUNTIME_TOOL_NAMES.fetch(tool, tool)
    end

    # "Claude 2.1.3, Gemini (not detected)"; the block names each key.
    def runtime_version_list(versions)
      return t("collavre.agent_gateways.runtime.none") if versions.empty?

      versions.map do |key, version|
        name = yield(key)
        version ? "#{name} #{version}" : t("collavre.agent_gateways.runtime.not_detected", name: name)
      end.join(", ")
    end

    def runtime_slots_text(slots)
      unknown = t("collavre.agent_gateways.runtime.unknown")
      t("collavre.agent_gateways.runtime.slots_value", active: slots.fetch("active", unknown), max: slots.fetch("max", unknown))
    end

    def gateway_beacon(gateway)
      payload = gateway_beacon_payload(gateway)
      tag.span(class: "gateway-beacon is-#{payload[:state]}", title: payload[:detail],
               data: { gateway_beacon_target: "beacon", gateway_id: gateway.id, state: payload[:state] }) do
        tag.span(class: "gateway-beacon__dot", aria: { hidden: true }) +
          tag.span(payload[:label], class: "gateway-beacon__label")
      end
    end

    # One gateway's row in the list poll; also what the beacon renders from.
    def gateway_beacon_payload(gateway)
      state = gateway.connection_state
      {
        id: gateway.id,
        state: state,
        label: t("collavre.agent_gateways.beacon.#{state}"),
        detail: gateway_beacon_detail(gateway, state),
        tunnel_status: (tunnel_status_text(gateway) if gateway.reverse?)
      }
    end

    # Why it is offline, for the tooltip. Only a fresh verdict has a reason
    # worth showing; a dropped tunnel is already spelled out under the name.
    def gateway_beacon_detail(gateway, state)
      return unless state == :offline && gateway.health_fresh?

      checked = t("collavre.agent_gateways.beacon.checked_ago", time: time_ago_in_words(gateway.health_checked_at))
      [ gateway.health_error.presence, checked ].compact.join(" · ")
    end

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
