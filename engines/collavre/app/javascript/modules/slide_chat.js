// Slide chat: the 💬 button under a slide opens the deck's chat beside the
// slide, with the slide already quoted. The chat is the regular chat page in
// an iframe (see lib/slide_chat_bridge); the two sides talk via postMessage.
//
//   slide view  --quote-->         chat: quote the slide on screen
//   chat        --slide-updated--> slide view: reload it when it changed
//   chat        --navigate-->      slide view: ← / → from the chat input

import { NAVIGATE_MESSAGE, QUOTE_MESSAGE, READY_MESSAGE, UPDATED_MESSAGE } from '../lib/slide_chat_messages'

const QUOTE_LENGTH = 500

// The text the agent receives as the quoted passage: the slide body, flattened.
export function slideQuoteText(contentEl, limit = QUOTE_LENGTH) {
  const text = (contentEl?.innerText ?? contentEl?.textContent ?? '').replace(/\s+/gu, ' ').trim()
  return text.length > limit ? `${text.slice(0, limit - 1)}…` : text
}

export function slideLabel(template, index) {
  return (template || 'Slide %{number}').replace('%{number}', String(index + 1))
}

// The slide and its ancestors within the deck, up to the deck root, read from
// the deck tree the page was rendered with (data-slide-parent-ids, aligned with
// data-slide-ids). The chat's own tree may not have loaded these rows.
export function slideAncestorIds(doc, slideId) {
  const container = doc.getElementById('slide-view')
  const ids = (container?.dataset.slideIds || '').split(',')
  const parents = (container?.dataset.slideParentIds || '').split(',')
  const parentOf = new Map(ids.map((id, i) => [ id, parents[i] ]))
  const chain = []
  let id = String(slideId)
  while (id && parentOf.has(id) && !chain.includes(id)) {
    chain.push(id)
    id = parentOf.get(id)
  }
  return chain
}

// slide_view announces slides on DOMContentLoaded, possibly before this module
// listens, so the first slide is read from the page itself.
function initialSlide(doc) {
  const container = doc.getElementById('slide-view')
  const ids = (container?.dataset.slideIds || '').split(',').filter(Boolean)
  if (ids.length === 0) return null
  const index = Math.min(Math.max(parseInt(container.dataset.initialIndex || '0', 10) || 0, 0), ids.length - 1)
  return { id: Number(ids[index]), index, total: ids.length }
}

// Whether an update from the chat touches the slide on screen.
function updatesSlide(data, slide) {
  return Boolean(slide) && (data.all || (data.creativeIds || []).map(String).includes(String(slide.id)))
}

class SlideChat {
  constructor(doc, win, panel, toggle) {
    Object.assign(this, { doc, win, panel, toggle })
    this.contentEl = doc.getElementById('slide-content')
    this.frame = null
    this.ready = false
    this.slide = initialSlide(doc)
    this.listening = new doc.defaultView.AbortController()
  }

  get open() {
    return !this.panel.hidden
  }

  listen() {
    const signal = this.listening.signal
    this.toggle.addEventListener('click', () => this.setOpen(!this.open), { signal })
    this.panel.querySelector('[data-slide-chat-close]')?.addEventListener('click', () => this.setOpen(false), { signal })
    this.doc.addEventListener('slide-view:changed', (event) => this.showing(event.detail), { signal })
    this.win.addEventListener('message', (event) => this.receive(event), { signal })
    return this
  }

  destroy() {
    this.listening.abort()
  }

  setOpen(open) {
    this.panel.hidden = !open
    this.toggle.setAttribute('aria-expanded', String(open))
    this.doc.body.classList.toggle('slide-chat-open', open)
    if (!open) return
    this.ensureFrame()
    this.quoteCurrentSlide()
  }

  showing(slide) {
    this.slide = slide
    if (this.open) this.quoteCurrentSlide()
  }

  receive(event) {
    if (event.origin !== this.win.location.origin || !this.frame || event.source !== this.frame.contentWindow) return
    const data = event.data || {}
    if (data.type === READY_MESSAGE) {
      this.ready = true
      if (this.open) this.quoteCurrentSlide()
    } else if (data.type === UPDATED_MESSAGE && updatesSlide(data, this.slide)) {
      this.doc.dispatchEvent(new this.win.CustomEvent('slide-view:reload'))
    } else if (data.type === NAVIGATE_MESSAGE && (data.step === 1 || data.step === -1)) {
      this.doc.dispatchEvent(new this.win.CustomEvent('slide-view:navigate', { detail: { step: data.step } }))
    }
  }

  ensureFrame() {
    if (this.frame) return
    this.frame = this.doc.createElement('iframe')
    this.frame.className = 'slide-chat-frame'
    this.frame.title = this.panel.dataset.frameTitle || ''
    this.frame.src = this.panel.dataset.src
    this.panel.appendChild(this.frame)
  }

  quoteCurrentSlide() {
    if (!this.frame || !this.ready || !this.slide) return
    const label = slideLabel(this.panel.dataset.slideLabel, this.slide.index)
    this.frame.contentWindow?.postMessage({
      type: QUOTE_MESSAGE,
      creativeId: this.slide.id,
      ancestorIds: slideAncestorIds(this.doc, this.slide.id),
      label,
      text: slideQuoteText(this.contentEl) || label,
    }, this.win.location.origin)
  }
}

export function installSlideChat(doc = document, win = window) {
  const panel = doc.getElementById('slide-chat')
  const toggle = doc.getElementById('slide-chat-toggle')
  if (!panel || !toggle) return null
  return new SlideChat(doc, win, panel, toggle).listen()
}

document.addEventListener('DOMContentLoaded', () => installSlideChat())
