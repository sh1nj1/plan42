import { Controller } from "@hotwired/stimulus"
import csrfFetch from "../../lib/api/csrf_fetch"

// Source tag of this button's own `collavre:loop-changed` announcements.
export const LOOP_CHANGED_SOURCE = "status-button"

const STATE_COLORS = {
  running: "var(--color-active)",
  pending_verification: "var(--color-warning)",
  completed: "var(--color-success)",
  awaiting_user: "var(--color-warning)",
  stuck: "var(--color-danger)",
  max_reached: "var(--color-warning)",
  paused: "var(--text-muted)"
}

// Shows the creative's repeat loop (/keep or a rule's run: until_done) and
// pauses, resumes or restarts it. Hidden when the creative has no loop.
// The requester gets no broadcast of their own loop actions, so a successful
// action is announced on the popup as `collavre:loop-changed` (the run chip
// refreshes on it) and the button refreshes on the run chip's announcements.
export default class extends Controller {
  static targets = ["button"]
  static values = { labels: Object }

  connect() {
    this._reset()
    this._onCreativeUpdated = this._handleCreativeUpdated.bind(this)
    document.addEventListener('creative:updated', this._onCreativeUpdated)
    this._onLoopChanged = (event) => { if (event.detail?.source !== LOOP_CHANGED_SOURCE) this._load() }
    this.element.addEventListener('collavre:loop-changed', this._onLoopChanged)
  }

  disconnect() {
    document.removeEventListener('creative:updated', this._onCreativeUpdated)
    this.element.removeEventListener('collavre:loop-changed', this._onLoopChanged)
  }

  async onPopupOpened({ creativeId }) {
    this._reset(creativeId)
    this._render()
    await this._load()
  }

  onPopupClosed() {
    this._reset()
    this._render()
  }

  async click() {
    const action = this.canWrite && actionFor(this.loop?.state)
    if (!action || !this._creativeId) return

    try {
      const response = await csrfFetch(`/creatives/${this._creativeId}/trigger_action`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action_name: action })
      })
      if (response.ok) {
        this.element.dispatchEvent(new CustomEvent('collavre:loop-changed', { detail: { source: LOOP_CHANGED_SOURCE } }))
        await this._load()
      }
    } catch (e) {
      console.error(`Failed to ${action} loop`, e)
    }
  }

  _reset(creativeId = null) {
    this._creativeId = creativeId
    this.canWrite = false
    this.loop = null
  }

  async _handleCreativeUpdated(event) {
    const { creativeId, originId } = event.detail || {}
    const myId = this._creativeId
    if (myId && (String(creativeId) === String(myId) || String(originId) === String(myId))) {
      await this._load()
    }
  }

  async _load() {
    const creativeId = this._creativeId
    if (!creativeId) return

    try {
      const response = await fetch(`/creatives/${creativeId}.json`, { cache: 'no-store' })
      if (!response.ok || creativeId !== this._creativeId) return

      const json = await response.json()
      this.canWrite = json.can_edit === true
      this.loop = json.trigger_loop?.state ? json.trigger_loop : null
      this._render()
    } catch (e) {
      console.error("Failed to load loop state", e)
    }
  }

  _render() {
    if (!this.hasButtonTarget) return
    const btn = this.buttonTarget
    const state = this.loop?.state
    btn.style.display = state ? '' : 'none'
    btn.classList.toggle('trigger-running', state === 'running')
    const icon = btn.querySelector('.trigger-zap-icon')
    if (icon) icon.style.color = state ? (STATE_COLORS[state] || "var(--text-muted)") : ''
    btn.title = state ? this._tooltip(state) : ''
  }

  _tooltip(state) {
    const labels = this.labelsValue || {}
    let tooltip = labels.states?.[state] || state
    tooltip += ` (${this.loop.current_iteration || 0}/${this.loop.max_iterations || 10})`
    const action = this.canWrite && actionFor(state)
    if (action && labels.actions?.[action]) tooltip += ` — ${labels.actions[action]}`
    return tooltip
  }
}

export function actionFor(state) {
  if (state === "running" || state === "pending_verification") return "pause"
  if (state === "paused" || state === "stuck" || state === "awaiting_user") return "resume"
  if (state === "completed" || state === "max_reached") return "restart"
  return null
}
