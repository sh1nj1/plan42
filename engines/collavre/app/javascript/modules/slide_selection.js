// Selecting part of a slide offers the same Review / Ask popup as a chat
// message or document mode. The pick goes to the slide chat (modules/
// slide_chat) as a quote of that part of the slide. Desktop only, like
// document mode: touch devices keep native selection.

import QuoteSelectionPopup, { quoteActionItems } from '../lib/quote_selection_popup'
import { selectionPopupSupported } from '../lib/creative_quote'
import { NON_TEXT_SELECTOR, rangeOffsetsIn } from '../lib/quote_text_ranges'

// The selected part of `contentEl`, or null when the selection is empty, lies
// outside the slide, or is on UI rather than slide text.
export function slideSelection(selection, contentEl) {
  if (!contentEl || !selection || selection.isCollapsed || selection.rangeCount === 0) return null
  const text = selection.toString().trim()
  if (!text) return null
  const range = selection.getRangeAt(0)
  const container = range.commonAncestorContainer
  const element = container.nodeType === 1 ? container : container.parentElement
  if (!element || !contentEl.contains(element) || element.closest(NON_TEXT_SELECTOR)) return null
  const offsets = rangeOffsetsIn(contentEl, range)
  return { text, ranges: offsets ? [ offsets ] : [], rect: range.getBoundingClientRect() }
}

class SlideSelection {
  constructor(doc, win, dataset, onPick) {
    Object.assign(this, { doc, win, dataset, onPick })
    this.contentEl = doc.getElementById('slide-content')
    this.popup = null
    this.pending = null
    this.listening = new win.AbortController()
  }

  listen() {
    const { signal } = this.listening
    this.contentEl.addEventListener('mouseup', () => this.win.requestAnimationFrame(() => this.offer()), { signal })
    // Paging or reloading replaces the slide, and with it whatever was
    // selected. Only the same slide moved to a new position (a refetched slide
    // list, content untouched) keeps it.
    this.doc.addEventListener('slide-view:changed', (event) => {
      const { id, moved } = event.detail || {}
      if (!moved || id === undefined || id !== this.slideId) this.dismiss()
      this.slideId = id
    }, { signal })
    return this
  }

  offer() {
    this.dismiss()
    if (!selectionPopupSupported(this.win)) return
    const picked = slideSelection(this.win.getSelection(), this.contentEl)
    if (!picked) return
    this.pending = picked
    this.popup ||= new QuoteSelectionPopup({ container: this.doc.body, onPick: kind => this.pick(kind) })
    this.popup.show(picked.rect, quoteActionItems(this.dataset))
  }

  pick(kind) {
    const picked = this.pending
    this.dismiss()
    this.win.getSelection()?.removeAllRanges()
    if (picked) this.onPick({ kind, text: picked.text, ranges: picked.ranges })
  }

  dismiss() {
    this.pending = null
    this.popup?.hide()
  }

  destroy() {
    this.listening.abort()
    this.popup?.destroy()
    this.popup = null
  }
}

export function installSlideSelection(doc, win, dataset, onPick) {
  if (!doc.getElementById('slide-content')) return null
  return new SlideSelection(doc, win, dataset, onPick).listen()
}
