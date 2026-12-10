import { Controller } from "@hotwired/stimulus"

const STATE_CLASSES = ["is-online", "is-offline", "is-unknown", "is-inactive"]

// Keeps the gateway list's connection beacons current. The server probes once
// a minute, so a slow poll is enough and nothing needs to be pushed.
export default class extends Controller {
  static targets = ["beacon", "tunnelStatus"]
  static values = { url: String, unknownLabel: String, interval: { type: Number, default: 30000 } }

  connect() {
    this.timer = setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  async refresh() {
    if (document.hidden) return

    try {
      const response = await fetch(this.urlValue, {
        headers: { Accept: "application/json" },
        credentials: "same-origin"
      })
      if (!response.ok) throw new Error(`HTTP ${response.status}`)

      this.render(await response.json())
    } catch (_error) {
      this.forget()
    }
  }

  render(gateways) {
    const byId = new Map(gateways.map((gateway) => [String(gateway.id), gateway]))
    this.beaconTargets.forEach((beacon) => {
      const gateway = byId.get(beacon.dataset.gatewayId)
      if (gateway) this.paint(beacon, gateway)
    })
    this.tunnelStatusTargets.forEach((status) => {
      const text = byId.get(status.dataset.gatewayId)?.tunnel_status
      if (text && status.textContent !== text) status.textContent = text
    })
  }

  // A verdict the page can no longer refresh is not one to keep showing.
  forget() {
    this.beaconTargets.forEach((beacon) => {
      if (beacon.dataset.state === "inactive") return

      this.paint(beacon, { state: "unknown", label: this.unknownLabelValue, detail: null })
    })
  }

  paint(beacon, { state, label, detail }) {
    beacon.classList.remove(...STATE_CLASSES)
    beacon.classList.add(`is-${state}`)
    beacon.dataset.state = state
    beacon.querySelector(".gateway-beacon__label").textContent = label
    if (detail) beacon.title = detail
    else beacon.removeAttribute("title")
  }
}
