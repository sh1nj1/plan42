const STORAGE_KEY = 'collavre:mobile-chat-on-reload'
const HISTORY_KEY = 'collavreMobileChat'

let activePopup

// The application imports this module before Turbo registers its window
// listener. A popup traversal must be consumed before Turbo starts a visit.
window.addEventListener('popstate', event => activePopup?.pop(event))

export default class PopupMobileHistory {
  constructor(popup) {
    this.popup = popup
  }

  connect() {
    activePopup = this
    window.addEventListener('pagehide', this.save)
    document.addEventListener('turbo:before-cache', this.closeForCache)
  }

  disconnect() {
    if (activePopup === this) activePopup = null
    window.removeEventListener('pagehide', this.save)
    document.removeEventListener('turbo:before-cache', this.closeForCache)
  }

  closeForCache = () => {
    // Promoted frame visits cache a snapshot after opening the target chat.
    if (window.Turbo?.navigator?.currentVisit?.willRender === false) return

    if (this.entryUrl && !this.popup.dockedMediaQuery.matches && this.popup.element.style.display === 'flex') {
      this.popup.close({ cleanHistory: false })
    }
  }

  get eligible() {
    return !this.popup.dockedMediaQuery.matches && !this.popup.isFullscreen()
  }

  get ownsEntry() {
    // Topic selection can replace the current URL while preserving our marker.
    return Boolean(this.entryUrl) && history.state?.[HISTORY_KEY] === this.entryUrl
  }

  open({ previousEntryUrl } = {}) {
    if (!this.eligible || this.ownsEntry) return

    // A Turbo restoration can reconnect the controller on a marked entry.
    // Adopt it only when the popup opens, leaving navigation alone while closed.
    this.entryUrl = history.state?.[HISTORY_KEY]
    if (this.entryUrl) return

    this.entryUrl = previousEntryUrl || location.href

    const state = { ...history.state, [HISTORY_KEY]: this.entryUrl }
    // Turbo initializes its state with replaceState on reload. Re-mark
    // the existing entry so repeated reloads still take only one Back.
    if (previousEntryUrl) history.replaceState(state, '')
    else history.pushState(state, '')
  }

  close() {
    if (!this.ownsEntry) return false
    if (!this.closing) {
      this.closing = true
      history.back()
    }
    return true
  }

  pop(event) {
    if (this.entryUrl !== location.href || event.state?.[HISTORY_KEY]) return false

    event.stopImmediatePropagation()
    this.closing = false
    this.entryUrl = null

    if (!this.popup.dockedMediaQuery.matches) this.popup.close()
    return true
  }

  save = () => {
    const { element, titleTarget } = this.popup
    const { creativeId, canComment } = element.dataset

    try {
      if (this.popup.dockedMediaQuery.matches || element.style.display !== 'flex' || !creativeId) {
        sessionStorage.removeItem(STORAGE_KEY)
        return
      }

      sessionStorage.setItem(STORAGE_KEY, JSON.stringify({
        url: location.href,
        userId: document.body.dataset.currentUserId,
        creativeId,
        canComment,
        creativeSnippet: titleTarget.dataset.originalLabel,
        previousEntryUrl: this.ownsEntry ? this.entryUrl : null,
      }))
    } catch {
      // Storage restrictions must not affect normal popup behavior.
    }
  }

  restore() {
    try {
      const raw = sessionStorage.getItem(STORAGE_KEY)
      sessionStorage.removeItem(STORAGE_KEY)
      if (!this.eligible || performance.getEntriesByType?.('navigation')[0]?.type !== 'reload') return

      const saved = JSON.parse(raw)
      if (saved?.url !== location.href || !/^\d+$/.test(saved.creativeId)) return
      if (saved.userId !== document.body.dataset.currentUserId) return

      const { creativeId, canComment, creativeSnippet, previousEntryUrl } = saved
      Object.assign(this.popup.element.dataset, { creativeId, canComment, creativeSnippet: creativeSnippet || '' })
      this.open({ previousEntryUrl })
      this.popup.openForCreative({ highlightId: this.popup.commentIdFromUrl() })
      return true
    } catch {
      // Storage restrictions and malformed records leave normal URL opens available.
    }
  }
}
