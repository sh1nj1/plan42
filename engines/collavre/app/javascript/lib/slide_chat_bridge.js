// The chat side of the slide chat (modules/slide_chat): this page runs inside
// the slide view's chat panel when opened with ?slide_chat=1. It quotes the
// part of the slide picked in the parent (Review / Ask) and tells the parent
// when a creative changed, so an agent's edit to the slide appears without
// leaving the chat. Selecting a quote in a message shows its slide (a creative
// navigator, see lib/creative_navigation).

import {
  CLOSE_MESSAGE, NAVIGATE_MESSAGE, QUOTE_MESSAGE, READY_MESSAGE, REVEAL_CLEAR_MESSAGE, REVEAL_MESSAGE, UPDATED_MESSAGE,
} from './slide_chat_messages'
import { quotedCreativeIds, registerCreativeNavigator } from './creative_navigation'
import { quoteSlide, quoteSlideSelection } from '../controllers/comments/slide_quote'
import { REVIEW_RESUMED_EVENT } from '../controllers/comments/review_quote_suspension'

export const EMBEDDED_CLASS = 'slide-chat-embedded'
export const CREATIVE_SYNCED_EVENT = 'collavre:creative-synced'
const HISTORY_APPLIED_EVENT = 'creative-history:applied'
const LIST_LOADED_EVENT = 'comments--list:loaded'
const SUBMIT_SETTLED_EVENT = 'comments--form:submit-settled'
const CLOSE_BUTTON_SELECTOR = '#close-comments-btn'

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

// Every way the popup closes itself (a tap on the close button, a swipe down,
// a back gesture) closes the panel instead: a hidden popup would leave the
// panel open and empty, and the reused frame could not show the chat again.
export function routePopupClose(win, post) {
  const popup = win.document.getElementById('comments-popup')
  const controller = popup && win.Stimulus?.getControllerForElementAndIdentifier(popup, 'comments--popup')
  if (!controller || controller.slideChatClose) return
  controller.slideChatClose = () => post({ type: CLOSE_MESSAGE })
  controller.close = controller.slideChatClose
}

const SLIDE_STEPS = { ArrowLeft: -1, ArrowRight: 1 }
const TEXT_FIELDS = [ 'TEXTAREA', 'INPUT' ]

// Keys an IME is composing, modified arrows (Alt+← is the chat's own back) and
// keys something else already handled are not paging.
function plainKey(event) {
  if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return false
  return !(event.altKey || event.ctrlKey || event.metaKey || event.shiftKey)
}

// Whether the arrows have nowhere else to go: outside any field, or in an empty
// text field, where the caret cannot move.
function arrowsFree(target) {
  if (target?.isContentEditable) return !target.textContent
  if (TEXT_FIELDS.includes(target?.tagName)) return !target.value
  return target?.tagName !== 'SELECT'
}

// ← / → in the chat page the slide, unless text being written needs them.
export function slideStep(event) {
  const step = SLIDE_STEPS[event.key] || 0
  return step && plainKey(event) && arrowsFree(event.target) ? step : 0
}

// Quoted creatives are slides of the deck (or creatives outside it, which the
// slide view opens on their own). Chat-message quotes stay with the chat.
export function slideNavigator(post) {
  return {
    reveal(quotes, { payload = {} } = {}) {
      const creativeIds = quotedCreativeIds(quotes)
      if (creativeIds.length === 0) return false
      const plain = quotes
        .filter(quote => quote.kind === 'creative')
        .map(({ text, ranges }) => ({ text, ranges: ranges || [] }))
      post({ type: REVEAL_MESSAGE, creativeIds, quotes: plain, url: payload.url || null })
      return true
    },
    clear() {
      post({ type: REVEAL_CLEAR_MESSAGE })
    },
  }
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
    if (!form) return
    const options = { label: data.label, ancestorIds: data.ancestorIds }
    if (data.selection) quoteSlideSelection(form, data.creativeId, data.text, { ...options, ...data.selection })
    else quoteSlide(form, data.creativeId, data.text, options)
  }, { signal })

  // The chat's own close button closes the panel instead of the chat page.
  doc.addEventListener('click', (event) => {
    if (!event.target?.closest?.(CLOSE_BUTTON_SELECTOR)) return
    event.preventDefault()
    event.stopImmediatePropagation()
    post({ type: CLOSE_MESSAGE })
  }, { signal, capture: true })

  doc.addEventListener(CREATIVE_SYNCED_EVENT, (event) => {
    const creativeIds = syncedCreativeIds(event.detail?.creative)
    if (creativeIds.length > 0) post({ type: UPDATED_MESSAGE, creativeIds })
  }, { signal })
  // Approving a proposed change applies it from this page, whose own edits are
  // not broadcast back to it; the slide on screen may be one of them.
  doc.addEventListener(HISTORY_APPLIED_EVENT, () => post({ type: UPDATED_MESSAGE, all: true }), { signal })

  // Opening the chat, switching its topic or sending a message resets the form,
  // quotes included, so each asks the slide view to quote a pending pick
  // again. The form's submit event does not bubble; capture still sees it.
  const requestQuote = (sent) => {
    if (!slideChatForm(win)) return
    routePopupClose(win, post)
    post({ type: READY_MESSAGE, sent })
  }
  doc.addEventListener(LIST_LOADED_EVENT, () => requestQuote(false), { signal })
  doc.addEventListener(SUBMIT_SETTLED_EVENT, () => requestQuote(true), { signal, capture: true })
  doc.addEventListener(REVIEW_RESUMED_EVENT, () => requestQuote(true), { signal, capture: true })

  doc.addEventListener('keydown', (event) => {
    const step = slideStep(event)
    if (!step) return
    event.preventDefault()
    post({ type: NAVIGATE_MESSAGE, step })
  }, { signal })
  const unregister = registerCreativeNavigator(slideNavigator(post))
  return {
    destroy: () => {
      unregister()
      listening.abort()
    },
  }
}
