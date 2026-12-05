import { commentsRequestedFromUrl } from '../../lib/utils/workspace_chat_navigation'

function storageKey() {
  const userId = document.body.dataset.currentUserId
  return userId && `collavre:docked-chat-on-reload:${userId}`
}

export function saveDockedChat(popup) {
  const key = storageKey()
  if (!key || !popup.isDocked() || popup.isFullscreen()) return

  const { creativeId, canComment } = popup.element.dataset
  try {
    sessionStorage.setItem(key, JSON.stringify({
      url: window.location.href,
      creativeId,
      canComment,
      creativeSnippet: popup.titleTarget.dataset.originalLabel,
    }))
  } catch {
    // Reload still opens the workspace's selected creative.
  }
}

function restoreDockedChat(popup) {
  const key = storageKey()
  if (!key || performance.getEntriesByType?.('navigation')[0]?.type !== 'reload') return

  const url = new URL(window.location.href)
  if (commentsRequestedFromUrl(url) || url.searchParams.has('topic_id')) return

  try {
    const saved = JSON.parse(sessionStorage.getItem(key))
    sessionStorage.removeItem(key)
    if (saved?.url !== url.href || !/^\d+$/.test(saved.creativeId)) return

    const { creativeId, canComment, creativeSnippet } = saved
    Object.assign(popup.element.dataset, { creativeId, canComment, creativeSnippet })
  } catch {
    // Reload still opens the workspace's selected creative.
  }
}

export function enterDockedMode(popup, { restore = false } = {}) {
  if (restore) restoreDockedChat(popup)

  const el = popup.element
  if (popup.dockedOpenTimeout) window.clearTimeout(popup.dockedOpenTimeout)
  el.classList.add('docked')
  el.classList.remove('open')
  el.style.position = ''
  el.style.top = ''
  el.style.left = ''
  el.style.right = ''
  el.style.bottom = ''
  el.style.width = ''
  el.style.height = ''
  delete el.dataset.resized
  popup.showPopup()

  if (el.dataset.creativeId) {
    scheduleDockedChatOpen(popup)
  } else if (popup.hasListTarget) {
    popup.listTarget.classList.add('docked-empty')
    popup.listTarget.textContent = el.dataset.dockedEmptyText || ''
  }
}

function scheduleDockedChatOpen(popup) {
  requestAnimationFrame(() => {
    popup.dockedOpenTimeout = window.setTimeout(() => {
      popup.dockedOpenTimeout = null
      if (!popup.element.isConnected || !popup.isDocked()) return
      popup.openForCreative({ highlightId: popup.commentIdFromUrl() })
    }, 0)
  })
}
