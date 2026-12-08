// The chat side of the slide chat (modules/slide_chat): this page runs inside
// the slide view's chat panel when opened with ?slide_chat=1. It quotes the
// slide the parent shows and tells the parent when a creative changed, so an
// agent's edit to the slide appears without leaving the chat.

import { QUOTE_MESSAGE, READY_MESSAGE, UPDATED_MESSAGE } from './slide_chat_messages'
import { quoteSlide } from '../controllers/comments/slide_quote'

export const EMBEDDED_CLASS = 'slide-chat-embedded'
export const CREATIVE_SYNCED_EVENT = 'collavre:creative-synced'
const HISTORY_APPLIED_EVENT = 'creative-history:applied'
const LIST_LOADED_EVENT = 'comments--list:loaded'
const SUBMIT_SETTLED_EVENT = 'comments--form:submit-settled'

export function isSlideChatFrame(win = window) {
  if (win.parent === win) return false
  return new URLSearchParams(win.location.search).get('slide_chat') === '1'
}

// The chat form once the fullscreen chat has opened on its creative.
export function slideChatForm(win = window) {
  const popup = win.document.getElementById('comments-popup')
  if (!popup || popup.style.display !== 'flex') return null
  const form = win.Stimulus?.getControllerForElementAndIdentifier(popup, 'comments--form')
  return form?.creativeId ? form : null
}

// Ids a synced creative may carry on the slide view's side: a shared deck
// shows the origin's children, a linked copy its own id.
export function syncedCreativeIds(creative) {
  if (!creative) return []
  return [ creative.id, creative.linked_id, creative.origin_id ].filter(Boolean).map(String)
}

export function installSlideChatBridge(win = window) {
  if (!isSlideChatFrame(win)) return null

  const doc = win.document
  const listening = new doc.defaultView.AbortController()
  const { signal } = listening
  const post = (message) => win.parent.postMessage(message, win.location.origin)
  doc.documentElement.classList.add(EMBEDDED_CLASS)

  win.addEventListener('message', (event) => {
    if (event.origin !== win.location.origin || event.source !== win.parent) return
    const data = event.data || {}
    if (data.type !== QUOTE_MESSAGE) return
    const form = slideChatForm(win)
    if (form) quoteSlide(form, data.creativeId, data.text, { label: data.label })
  }, { signal })

  doc.addEventListener(CREATIVE_SYNCED_EVENT, (event) => {
    const creativeIds = syncedCreativeIds(event.detail?.creative)
    if (creativeIds.length > 0) post({ type: UPDATED_MESSAGE, creativeIds })
  }, { signal })
  // Approving a proposed change applies it from this page, whose own edits are
  // not broadcast back to it; the slide on screen may be one of them.
  doc.addEventListener(HISTORY_APPLIED_EVENT, () => post({ type: UPDATED_MESSAGE, all: true }), { signal })

  // Opening the chat, switching its topic or sending a message resets the form,
  // quotes included, so each asks the slide view to quote its slide again. The
  // form's submit event does not bubble; capture still sees it.
  const requestQuote = () => {
    if (slideChatForm(win)) post({ type: READY_MESSAGE })
  }
  doc.addEventListener(LIST_LOADED_EVENT, requestQuote, { signal })
  doc.addEventListener(SUBMIT_SETTLED_EVENT, requestQuote, { signal, capture: true })
  return { destroy: () => listening.abort() }
}
