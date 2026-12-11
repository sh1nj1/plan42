import { Controller } from '@hotwired/stimulus'
import CommonPopup, { elementAnchor } from '../../lib/common_popup'

// Per-message run options for CLI Proxy agents (reasoning effort).
// The fields sit inside the comment form, so FormData sends them with every
// message. A choice is remembered per topic in localStorage and never touches
// the agent's own defaults. The full-message view (no topic selected) posts to
// the creative's main topic, so it shares that topic's choice; with no topic
// at all nothing is remembered, since a shared key would leak across creatives.
export const STORAGE_PREFIX = 'collavre:agent-run-options:topic:'

// A regular submit sends the panel with FormData(form); sends that build their
// own FormData (question quotes) copy the fields over with this.
export function appendRunOptions(form, formData) {
  new FormData(form).forEach((value, name) => {
    if (name.startsWith('comment[agent_run_options]')) formData.append(name, value)
  })
}

export default class extends Controller {
  static targets = ['panel', 'toggle', 'effort', 'context', 'contextBar', 'cumulative', 'cumulativeBar']

  connect() {
    this.topicId = null
    this.mainTopicId = null
    this.handleTopicChange = this.handleTopicChange.bind(this)
    this.handleUsageChange = this.handleUsageChange.bind(this)
    this.popup = this.element.closest('#comments-popup') || document
    this.popup.addEventListener('comments--topics:change', this.handleTopicChange)
    this.popup.addEventListener('comments--topics:token-usage-changed', this.handleUsageChange)
    this.menu = new CommonPopup(this.panelTarget, {
      renderItem: (item) => item.html,
      onSelect: (item) => this.selectEffort(item.value),
      onClose: () => this.anchor?.setAttribute('aria-expanded', 'false')
    })
    this.restore()
  }

  disconnect() {
    this.menu.hide()
    this.usageRequest?.abort()
    this.popup.removeEventListener('comments--topics:change', this.handleTopicChange)
    this.popup.removeEventListener('comments--topics:token-usage-changed', this.handleUsageChange)
  }

  // The topics controller announces a selection whenever one resolves, not
  // only when the user picks a topic: opening a chat fires it once the topics
  // and messages have loaded. A panel opened during that load must stay up, so
  // it is refreshed in place for the new topic instead of being closed. (A
  // topic the user clicks closes it anyway, as any outside click does.)
  handleTopicChange(event) {
    this.topicId = event.detail?.topicId || null
    this.mainTopicId = event.detail?.mainTopicId || null
    this.restore()
    if (this.menu.isOpen()) this.renderMenu()
    this.refreshUsage()
  }

  handleUsageChange(event) {
    const activeTopicId = this.topicId || this.mainTopicId
    if (activeTopicId && String(event.detail?.topicId) === String(activeTopicId)) this.refreshUsage()
  }

  get usageUrl() {
    const id = this.topicId || this.mainTopicId
    const creativeId = this.popup.dataset?.creativeId
    return id && creativeId ? `/creatives/${creativeId}/topics/${id}/token_usage` : null
  }

  async refreshUsage() {
    if (!this.hasContextTarget) return

    const url = this.usageUrl
    this.usageRequest?.abort()
    if (url !== this.previousUsageUrl) this.renderUsage()
    this.previousUsageUrl = url
    if (!url) return

    const request = new AbortController()
    this.usageRequest = request
    try {
      const response = await fetch(url, { signal: request.signal, headers: { Accept: 'application/json' } })
      const data = response.ok ? await response.json() : null
      if (!request.signal.aborted && url === this.usageUrl) this.renderUsage(data)
    } catch (_error) {
      if (!request.signal.aborted && url === this.usageUrl) this.renderUsage()
    }
  }

  renderUsage(data) {
    const context = this.contextTarget
    const locale = document.documentElement.lang || undefined
    const numbers = new Intl.NumberFormat(locale)
    const format = (template, values) => template.replace(/%\{(\w+)\}/g, (_, key) => values[key])
    const ratio = data?.context_tokens == null ? null : data.context_tokens / data.context_limit

    context.textContent = context.dataset.unavailable
    this.contextBarTarget.hidden = ratio === null
    this.toggleTarget.style.removeProperty('--context-progress')
    if (ratio !== null) {
      const percent = new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 1 }).format(ratio)
      context.textContent = format(data.default_context_limit ? context.dataset.defaultLimit : context.dataset.modelLimit, {
        tokens: numbers.format(data.context_tokens), limit: numbers.format(data.context_limit), percent
      })
      const progress = `${Math.min(ratio, 1) * 100}%`
      this.toggleTarget.style.setProperty('--context-progress', progress)
      this.contextBarTarget.style.setProperty('--context-progress', progress)
    }
    this.renderCumulativeUsage(data, numbers, format)
    this.reposition()
  }

  renderCumulativeUsage(data, numbers, format) {
    const cumulative = this.cumulativeTarget
    const available = data?.cumulative_tokens != null
    this.cumulativeBarTarget.hidden = !available
    cumulative.textContent = cumulative.dataset.unavailable
    if (!available) return

    cumulative.textContent = format(cumulative.dataset.total, {
      tokens: numbers.format(data.cumulative_tokens), limit: numbers.format(data.cumulative_limit)
    })
    const progress = Math.min(data.cumulative_tokens / data.cumulative_limit, 1) * 100
    this.cumulativeBarTarget.style.setProperty('--context-progress', `${progress}%`)
  }

  // The comment form resets itself after every send. The reset event fires
  // before the fields are cleared, so the choice goes back afterwards — from
  // storage, or from the values captured here when there is no topic key.
  afterReset() {
    const current = { reasoning_effort: this.effortTarget.value }
    setTimeout(() => this.restore(current), 0)
  }

  toggle() {
    this.openFrom(this.toggleTarget)
  }

  openFrom(anchor) {
    const sameAnchor = this.anchor === anchor
    if (this.menu.isOpen()) {
      this.menu.hide()
      if (sameAnchor) return
    }
    this.anchor = anchor
    this.renderMenu()
    this.menu.showAt(elementAnchor(this.anchor))
    this.anchor.setAttribute('aria-expanded', 'true')
    this.anchor.focus()
    this.refreshUsage()
  }

  renderMenu() {
    const items = Array.from(this.effortTarget.options, (option) => {
      const label = document.createElement('span')
      label.textContent = `${option.selected ? '✓ ' : ''}${option.textContent}`
      return { value: option.value, html: label.outerHTML }
    })
    this.menu.setItems(items)
    this.menu.setActiveIndex(this.effortTarget.selectedIndex)
  }

  keepOpen(event) {
    event.stopPropagation()
  }

  reposition() {
    this.menu.reposition()
  }

  close() {
    this.menu.hide()
    this.anchor?.focus()
  }

  keydown(event) {
    const summary = this.panelTarget.querySelector('summary')
    if (event.key === 'Tab' && !event.shiftKey && this.menu.isOpen() && summary) {
      event.preventDefault()
      summary.focus()
      return
    }
    if (event.key === 'Tab' && event.shiftKey && summary) return
    if (this.menu.handleKey(event)) {
      event.preventDefault()
      event.stopPropagation()
    }
  }

  selectEffort(value) {
    this.effortTarget.value = value
    this.change()
    this.menu.hide()
    this.anchor?.focus()
  }

  change() {
    this.persist()
    this.render()
  }

  storageKey() {
    const topicId = this.topicId || this.mainTopicId
    const userId = document.body.dataset.currentUserId
    return topicId && userId ? `${STORAGE_PREFIX}${topicId}:user:${userId}` : null
  }

  persist() {
    const key = this.storageKey()
    if (!key) return
    const value = { reasoning_effort: this.effortTarget.value }
    try {
      if (value.reasoning_effort) {
        localStorage.setItem(key, JSON.stringify(value))
      } else {
        localStorage.removeItem(key)
      }
    } catch (_error) {
      // Storage may be unavailable (private mode); the choice still applies
      // to the messages sent from this page.
    }
  }

  restore(unkeyed = {}) {
    const key = this.storageKey()
    let stored = unkeyed
    try {
      if (key) stored = JSON.parse(localStorage.getItem(key) || '{}') || {}
    } catch (_error) {
      stored = {}
    }
    this.effortTarget.value = stored.reasoning_effort || ''
    // A stored effort the <select> no longer offers leaves no option selected.
    if (this.effortTarget.value !== (stored.reasoning_effort || '')) this.effortTarget.value = ''
    this.render()
  }

  render() {
    const levels = { none: 0, minimal: 1, low: 1, medium: 2, high: 3, xhigh: 4, max: 4 }
    this.toggleTarget.style.setProperty('--thinking-level', levels[this.effortTarget.value] || 0)
    this.toggleTarget.title = this.effortTarget.selectedOptions[0]?.textContent || ''
    this.toggleTarget.classList.toggle('active', Boolean(this.effortTarget.value))
  }
}
