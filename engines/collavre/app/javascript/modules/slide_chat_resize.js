// The divider between the slide and the slide chat (modules/slide_chat) on wide
// screens: dragging it, or pressing ← / → / Home / End on it, sets the chat's
// width, which is remembered across visits. The width lives in the
// --slide-chat-width property on <body>, which both the chat panel and the
// slide beside it read (collavre/slide_view.css); without a chosen width the
// stylesheet's default applies. Narrow screens hide the divider and show the
// chat as a bottom sheet instead.

export const STORAGE_KEY = 'collavre:slide-chat-width'
export const MIN_CHAT_WIDTH = 320
// The slide keeps at least this much room beside the chat.
export const MIN_SLIDE_WIDTH = 320
const MAX_CHAT_SHARE = 0.75
const KEY_STEP = 16
const KEY_STEP_LARGE = 64
const RESIZING_CLASS = 'slide-chat-resizing'

export function chatWidthBounds(viewportWidth) {
  const max = Math.min(viewportWidth * MAX_CHAT_SHARE, viewportWidth - MIN_SLIDE_WIDTH)
  return { min: MIN_CHAT_WIDTH, max: Math.round(Math.max(MIN_CHAT_WIDTH, max)) }
}

export function clampChatWidth(width, viewportWidth) {
  const { min, max } = chatWidthBounds(viewportWidth)
  return Math.round(Math.min(Math.max(width, min), max))
}

function readStoredWidth(win) {
  try {
    const width = parseInt(win.localStorage.getItem(STORAGE_KEY), 10)
    return width > 0 ? width : null
  } catch {
    return null
  }
}

function storeWidth(win, width) {
  try {
    win.localStorage.setItem(STORAGE_KEY, String(width))
  } catch {
    // Private mode or a full quota: the width just lasts for this page.
  }
}

// How far a key moves the divider; the chat sits right of it, so ← widens it.
function keyDelta(event, current, { min, max }) {
  const step = event.shiftKey ? KEY_STEP_LARGE : KEY_STEP
  const deltas = { ArrowLeft: step, ArrowRight: -step, Home: max - current, End: min - current }
  return deltas[event.key]
}

class SlideChatResize {
  constructor(doc, win, panel, divider) {
    Object.assign(this, { doc, win, panel, divider })
    this.width = readStoredWidth(win)
    this.dragging = null
    this.listening = new win.AbortController()
  }

  listen() {
    const { signal } = this.listening
    this.divider.addEventListener('pointerdown', event => this.startDrag(event), { signal })
    // The document, not the divider, follows the drag: pointer capture is not
    // always granted, and the pointer soon leaves the thin divider.
    this.doc.addEventListener('pointermove', event => this.drag(event), { signal })
    this.doc.addEventListener('pointerup', event => this.endDrag(event), { signal })
    this.doc.addEventListener('pointercancel', event => this.endDrag(event), { signal })
    this.divider.addEventListener('keydown', event => this.keydown(event), { signal })
    this.win.addEventListener('resize', () => this.refresh(), { signal })
    this.refresh()
    return this
  }

  destroy() {
    this.listening.abort()
    this.doc.body.classList.remove(RESIZING_CLASS)
  }

  get viewportWidth() {
    return this.win.innerWidth
  }

  // The chosen width fitted to the current window. The choice itself is kept,
  // so a window narrowed for a while gets the user's split back once it widens.
  get fittedWidth() {
    return this.width === null ? null : clampChatWidth(this.width, this.viewportWidth)
  }

  // The chat's width on screen: the fitted choice, else what the stylesheet gives.
  get currentWidth() {
    return this.fittedWidth ?? Math.round(this.panel.getBoundingClientRect().width)
  }

  // Applies the chosen width, refitted to the window, and announces it.
  refresh() {
    if (this.width !== null) this.doc.body.style.setProperty('--slide-chat-width', `${this.fittedWidth}px`)
    const { min, max } = chatWidthBounds(this.viewportWidth)
    this.divider.setAttribute('aria-valuemin', String(min))
    this.divider.setAttribute('aria-valuemax', String(max))
    this.divider.setAttribute('aria-valuenow', String(this.currentWidth))
  }

  // A resize by the user is a new choice, fitted to the window it was made in.
  resizeTo(width) {
    this.width = clampChatWidth(width, this.viewportWidth)
    this.refresh()
  }

  startDrag(event) {
    if (event.button !== 0) return
    event.preventDefault()
    this.dragging = event.pointerId
    this.divider.setPointerCapture?.(event.pointerId)
    // The chat frame would otherwise swallow the pointer once it crosses it.
    this.doc.body.classList.add(RESIZING_CLASS)
  }

  drag(event) {
    if (this.dragging !== event.pointerId) return
    this.resizeTo(this.viewportWidth - event.clientX)
  }

  endDrag(event) {
    if (this.dragging !== event.pointerId) return
    this.dragging = null
    this.divider.releasePointerCapture?.(event.pointerId)
    this.doc.body.classList.remove(RESIZING_CLASS)
    if (this.width !== null) storeWidth(this.win, this.width)
  }

  keydown(event) {
    const current = this.currentWidth
    const delta = keyDelta(event, current, chatWidthBounds(this.viewportWidth))
    if (delta === undefined) return
    event.preventDefault()
    // The deck's window-level arrow keys would otherwise change the slide too.
    event.stopPropagation()
    this.resizeTo(current + delta)
    storeWidth(this.win, this.width)
  }
}

export function installSlideChatResize(doc, win, panel) {
  const divider = panel.querySelector('.slide-chat-divider')
  if (!divider) return null
  return new SlideChatResize(doc, win, panel, divider).listen()
}
