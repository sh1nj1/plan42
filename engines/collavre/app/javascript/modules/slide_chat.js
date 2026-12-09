// Slide chat: the chat (comment icon) button under a slide opens the deck's chat
// beside the slide. The chat is the regular chat page in an iframe (see
// lib/slide_chat_bridge); the two sides talk via postMessage. Opening the chat
// or paging the deck quotes nothing: a part of the slide picked with Review /
// Ask (modules/slide_selection) goes to the chat as its own quote, opening the
// chat first when it is closed.
//
//   slide view  --quote-->         chat: quote the part of the slide picked
//   chat        --slide-updated--> slide view: reload it when it changed
//   chat        --navigate-->      slide view: ← / → from the chat input
//   chat        --close-->         slide view: the chat's own close button
//   chat        --ready-->         slide view: quote a pending pick again (input was reset)
//   chat        --reveal-->        slide view: go to a quoted slide (modules/slide_reveal)
//   chat        --reveal-clear-->  slide view: drop that highlight
//
// On wide screens a divider between the slide and the chat resizes the chat
// (modules/slide_chat_resize).

import {
  CLOSE_MESSAGE, NAVIGATE_MESSAGE, QUOTE_MESSAGE, READY_MESSAGE, REVEAL_CLEAR_MESSAGE, REVEAL_MESSAGE, UPDATED_MESSAGE,
} from '../lib/slide_chat_messages'
import { installSlideSelection } from './slide_selection'
import { installSlideChatResize } from './slide_chat_resize'
import { SlideReveal } from './slide_reveal'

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

// slide_view announces the first slide on DOMContentLoaded, possibly before
// this module listens, so it is read from the page itself. Any other starting
// slide (?slide=N) is fetched while the page still shows the deck root, so
// nothing on it can be quoted until slide_view announces it has loaded.
function initialSlide(doc) {
  const container = doc.getElementById('slide-view')
  const ids = (container?.dataset.slideIds || '').split(',').filter(Boolean)
  if (ids.length === 0) return null
  const index = Math.min(Math.max(parseInt(container.dataset.initialIndex || '0', 10) || 0, 0), ids.length - 1)
  return index === 0 ? { id: Number(ids[0]), index, total: ids.length } : null
}

// Whether an update from the chat touches the slide on screen.
function updatesSlide(data, slide) {
  return Boolean(slide) && (data.all || (data.creativeIds || []).map(String).includes(String(slide.id)))
}

class SlideChat {
  constructor(doc, win, panel, toggle) {
    Object.assign(this, { doc, win, panel, toggle })
    this.frame = null
    this.ready = false
    this.slide = initialSlide(doc)
    this.picked = null
    this.revealer = new SlideReveal(doc, win)
    this.listening = new doc.defaultView.AbortController()
  }

  get open() {
    return !this.panel.hidden
  }

  listen() {
    const signal = this.listening.signal
    this.toggle.addEventListener('click', () => this.setOpen(!this.open), { signal })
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
    this.resize?.refresh()
  }

  showing(slide) {
    this.slide = slide
    if (String(this.picked?.slide.id) !== String(slide?.id)) this.picked = null
    // The same slide moved by a refetched slide list: label it at its new place.
    else if (this.picked) this.picked.slide = slide
    this.revealer.showing(slide)
  }

  receive(event) {
    if (event.origin !== this.win.location.origin || !this.frame || event.source !== this.frame.contentWindow) return
    const data = event.data || {}
    this.handlers[data.type]?.call(this, data)
  }

  get handlers() {
    return {
      [READY_MESSAGE]: this.chatReady,
      [CLOSE_MESSAGE]: () => this.setOpen(false),
      [UPDATED_MESSAGE]: this.slideUpdated,
      [NAVIGATE_MESSAGE]: this.navigate,
      [REVEAL_MESSAGE]: data => this.revealer.reveal(data, this.slide),
      [REVEAL_CLEAR_MESSAGE]: () => this.revealer.clear(),
    }
  }

  chatReady(data) {
    this.ready = true
    // Sending clears the chat input; a selection already sent is done.
    if (data.sent) this.picked = null
    this.flushSelection()
  }

  slideUpdated(data) {
    if (updatesSlide(data, this.slide)) this.doc.dispatchEvent(new this.win.CustomEvent('slide-view:reload'))
  }

  navigate(data) {
    if (data.step !== 1 && data.step !== -1) return
    this.doc.dispatchEvent(new this.win.CustomEvent('slide-view:navigate', { detail: { step: data.step } }))
  }

  ensureFrame() {
    if (this.frame) return
    this.frame = this.doc.createElement('iframe')
    this.frame.className = 'slide-chat-frame'
    this.frame.title = this.panel.dataset.frameTitle || ''
    this.frame.src = this.panel.dataset.src
    this.panel.appendChild(this.frame)
  }

  // A part of the slide on screen, picked as `kind` ('review' | 'question').
  // The chat input resets while the chat opens or switches topic, so the pick
  // is quoted again each time, until it is sent or the slide changes; the chat
  // skips a pick it already shows.
  quoteSelection({ kind, text, ranges = [] }) {
    if (!this.slide || !text) return
    this.picked = { kind, text, ranges, slide: this.slide }
    if (!this.open) this.setOpen(true)
    this.flushSelection()
  }

  flushSelection() {
    const pick = this.picked
    if (!pick || !this.frame || !this.ready || !this.open) return
    const label = slideLabel(this.panel.dataset.slideLabel, pick.slide.index)
    this.post({
      type: QUOTE_MESSAGE, ...this.slideTarget(pick.slide), label, text: pick.text,
      selection: { kind: pick.kind, ranges: pick.ranges.map(range => ({ id: pick.slide.id, ...range })) },
    })
  }

  slideTarget(slide) {
    return { creativeId: slide.id, ancestorIds: slideAncestorIds(this.doc, slide.id) }
  }

  post(message) {
    this.frame.contentWindow?.postMessage(message, this.win.location.origin)
  }
}

// After PDD start the slide view reloads with ?topic_id= (the kickoff topic,
// already in the chat's src): open the chat on it, then drop the parameter so
// a later reload does not reopen the chat.
function openKickoffTopic(chat, win) {
  chat.setOpen(true)
  const url = new win.URL(win.location.href)
  url.searchParams.delete('topic_id')
  win.history.replaceState(win.history.state, '', url)
}

export function installSlideChat(doc = document, win = window) {
  const panel = doc.getElementById('slide-chat')
  const toggle = doc.getElementById('slide-chat-toggle')
  if (!panel || !toggle) return null
  const chat = new SlideChat(doc, win, panel, toggle).listen()
  chat.selection = installSlideSelection(doc, win, panel.dataset, pick => chat.quoteSelection(pick))
  chat.resize = installSlideChatResize(doc, win, panel)
  if (panel.dataset.openOnLoad === 'true') openKickoffTopic(chat, win)
  const destroy = chat.destroy.bind(chat)
  chat.destroy = () => {
    chat.selection?.destroy()
    chat.resize?.destroy()
    destroy()
  }
  return chat
}

document.addEventListener('DOMContentLoaded', () => installSlideChat())
