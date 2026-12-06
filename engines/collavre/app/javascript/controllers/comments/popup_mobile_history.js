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
    if (this.url && !this.popup.dockedMediaQuery.matches && this.popup.element.style.display === 'flex') {
      this.popup.close({ cleanHistory: false })
    }
  }

  get eligible() {
    return !this.popup.dockedMediaQuery.matches && !this.popup.isFullscreen()
  }

  get ownsEntry() {
    return this.url === location.href && history.state?.[HISTORY_KEY] === this.url
  }

  open({ reuseEntry = false } = {}) {
    if (!this.eligible) return

    this.url = location.href
    if (this.ownsEntry) return

    const state = { ...history.state, [HISTORY_KEY]: this.url }
    // Turbo initializes its state with replaceState on reload. Re-mark
    // the existing entry so repeated reloads still take only one Back.
    if (reuseEntry) history.replaceState(state, '')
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
    if (this.url !== location.href || event.state?.[HISTORY_KEY]) return false

    event.stopImmediatePropagation()
    this.closing = false
    this.url = null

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
        reuseEntry: this.ownsEntry,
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

      const { creativeId, canComment, creativeSnippet, reuseEntry } = saved
      Object.assign(this.popup.element.dataset, { creativeId, canComment, creativeSnippet: creativeSnippet || '' })
      this.open({ reuseEntry })
      this.popup.openForCreative()
      return true
    } catch {
      // Storage restrictions and malformed records leave normal URL opens available.
    }
  }
}
