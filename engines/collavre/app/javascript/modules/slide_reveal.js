// The slide view's side of selecting a quote in the slide chat (see
// lib/creative_navigation): go to the quoted slide and highlight the quoted
// passage on it, the way the workspace selects the quoted row. A quoted
// creative outside the deck opens in a new tab, keeping the slide view.

import { bodyText, compactText, domRangesAt, findTextIn } from '../lib/quote_text_ranges'

// Same name as the chat's highlight, so ::highlight(quote-source) styles both.
export const HIGHLIGHT_NAME = 'quote-source'

// The deck index of the first quoted creative that is a slide, or -1.
export function revealIndex(slideIds, creativeIds) {
  const deck = slideIds.map(String)
  for (const id of creativeIds || []) {
    const index = deck.indexOf(String(id))
    if (index >= 0) return index
  }
  return -1
}

// Ends a slide quote clipped to its first characters (modules/slide_chat).
export const TRUNCATION_MARK = '…'

// The quoted text on the slide; a clipped slide quote is found by the part it
// kept, since the slide has no mark where it was clipped.
function findQuoteText(contentEl, text) {
  const found = findTextIn([ contentEl ], text)
  if (found.length || !text.endsWith(TRUNCATION_MARK)) return found
  return findTextIn([ contentEl ], text.slice(0, -TRUNCATION_MARK.length))
}

// A stored range when the slide still has that text there; otherwise the
// quoted text looked up again anywhere on the slide.
function quoteSegments(contentEl, slideId, quote) {
  const text = bodyText(contentEl)
  const own = (quote.ranges || []).filter(range => String(range.id) === String(slideId))
  const anchored = own.filter(({ start, end, text: rangeText }) =>
    compactText(text.slice(start, end)) === compactText(rangeText ?? quote.text))
  if (anchored.length) return anchored.map(({ start, end }) => ({ body: contentEl, start, end }))
  return findQuoteText(contentEl, quote.text || '')
}

export function slideQuoteRanges(contentEl, slideId, quotes) {
  if (!contentEl) return []
  return (quotes || [])
    .flatMap(quote => quoteSegments(contentEl, slideId, quote))
    .flatMap(({ body, start, end }) => domRangesAt(body, start, end))
}

export class SlideReveal {
  constructor(doc, win) {
    Object.assign(this, { doc, win })
    this.contentEl = doc.getElementById('slide-content')
    this.pending = null
  }

  get slideIds() {
    return (this.doc.getElementById('slide-view')?.dataset.slideIds || '').split(',').filter(Boolean)
  }

  // `current` is the slide on screen; another slide is paged to first and
  // highlighted once it has loaded (showing).
  reveal({ creativeIds, quotes, url }, current) {
    const index = revealIndex(this.slideIds, creativeIds)
    if (index < 0) {
      this.clear()
      if (url) this.win.open(url, '_blank', 'noopener')
      return
    }
    this.pending = { id: this.slideIds[index], quotes }
    if (String(current?.id) === this.pending.id) this.paint()
    else this.doc.dispatchEvent(new this.win.CustomEvent('slide-view:goto', { detail: { index } }))
  }

  // A slide was shown: the revealed one (paged to, or reloaded after an edit)
  // gets its highlight back; any other slide has none.
  showing(slide) {
    if (this.pending && String(slide?.id) === this.pending.id) this.paint()
    else this.unpaint()
  }

  clear() {
    this.pending = null
    this.unpaint()
  }

  paint() {
    const highlights = this.win.CSS?.highlights
    const ranges = slideQuoteRanges(this.contentEl, this.pending.id, this.pending.quotes)
    if (highlights && this.win.Highlight) highlights.set(HIGHLIGHT_NAME, new this.win.Highlight(...ranges))
    const first = ranges[0]?.startContainer?.parentElement
    // After the slide view resets its scroll for the new slide.
    if (first) this.win.requestAnimationFrame(() => this.win.requestAnimationFrame(() =>
      first.scrollIntoView?.({ behavior: 'smooth', block: 'center' })))
  }

  unpaint() {
    this.win.CSS?.highlights?.delete(HIGHLIGHT_NAME)
  }
}
