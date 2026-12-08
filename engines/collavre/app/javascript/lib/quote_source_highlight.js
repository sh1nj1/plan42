// Clicking a quote in a chat message selects where it came from: the source
// creative row (or chat message) is marked selected and the exact quoted
// passage stays highlighted until the user selects another block or quote,
// clicks the same quote again, or presses Escape. One quote is active at a
// time across the page.
//
// The message carries its quote anchors in data-quote-source (see
// Comment::QuoteAnchors#quote_source_payload). A source that is not on the
// page (another document, a collapsed branch) opens the quoted creative and
// the highlight is applied once its rows render.

import { setExpanded } from '../creatives/drag_drop/dom'
import { compactText, domRangesAt, findTextIn, bodyText, rangeOffsetsIn } from './quote_text_ranges'
import { quotesForTrigger, TRIGGER_SELECTOR } from './quote_trigger'
import { requestQuoteHistory } from './quote_history'
import { WORKSPACE_FRAME_ID } from './utils/filter_navigation'
import { isPlainLinkClick, visitWorkspaceCreative } from './utils/creative_link_navigation'

export const HIGHLIGHT_NAME = 'quote-source'
export const SOURCE_CLASS = 'quote-source-selected'
export const TRIGGER_CLASS = 'quote-trigger-active'
export const PENDING_KEY = 'collavre:pending-quote-source'
const PENDING_TTL_MS = 30000
const PENDING_WAIT_MS = 8000

const ROW_SELECTOR = 'creative-tree-row'
const CREATIVE_BODY_SELECTOR = '.creative-content, .creative-title-content'
const COMMENT_BODY_SELECTOR = '.comment-content'
const INLINE_COMMENT_TAGS = 'a, abbr, b, bdi, bdo, cite, code, del, em, i, img, ins, kbd, mark, q, s, samp, small, span, strong, sub, sup, time, u, var, wbr'

let state = null
let stopPendingActivation = null
let installed = null

function sourceElement(kind, id, doc) {
  if (!id) return null
  const selector = kind === 'creative'
    ? `${ROW_SELECTOR}[creative-id="${CSS.escape(String(id))}"]`
    : `.comment-item[data-comment-id="${CSS.escape(String(id))}"]`
  return doc.querySelector(selector)
}

// Collapsing a loaded branch leaves its rows inside the hidden container.
function revealCreativeRow(row, doc) {
  const selector = '.creative-children[data-expanded="false"]'
  let container = row.closest(selector)
  while (container) {
    const parent = sourceElement('creative', container.id.slice('creative-children-'.length), doc)
    setExpanded(parent, true, container)
    container = container.parentElement.closest(selector)
  }
}

function bodyOf(kind, element) {
  return element?.querySelector(kind === 'creative' ? CREATIVE_BODY_SELECTOR : COMMENT_BODY_SELECTOR) || null
}

// A creative row and the rows below it that are on the page, in page order.
function subtreeRows(creativeId, doc) {
  const rows = [...doc.querySelectorAll(ROW_SELECTOR)]
  const parents = new Map(rows.map(row => [row.getAttribute('creative-id'), row.getAttribute('parent-id')]))
  const root = String(creativeId)
  return rows.filter((row) => {
    const seen = new Set()
    let id = row.getAttribute('creative-id')
    while (id && !seen.has(id)) {
      if (id === root) return true
      seen.add(id)
      id = parents.get(id)
    }
    return false
  })
}

// Where to look when the stored offsets no longer match: the anchored
// sources first, then the message's quote target (and, for a creative, the
// rows under it — a multi-row quote targets their common ancestor).
function scopeElements(quote, doc) {
  if (quote.kind === 'creative') return quote.scopeId ? subtreeRows(quote.scopeId, doc) : []
  const element = sourceElement('comment', quote.scopeId, doc)
  return element ? [element] : []
}

function uniqueElements(elements) {
  return [...new Set(elements.filter(Boolean))]
}

function segmentsFor(kind, elements, text) {
  const bodies = elements.map(element => bodyOf(kind, element)).filter(Boolean)
  return findTextIn(bodies, text).map(segment => ({
    ...segment,
    element: elements.find(element => bodyOf(kind, element) === segment.body),
  }))
}

// The whole text, else each of its lines: a selection across rows also
// picks up row UI (toggles, progress) that is not part of any body.
function textSegments(kind, elements, text) {
  const whole = segmentsFor(kind, elements, text)
  if (whole.length) return whole
  const lines = text.split(/\n+/u).filter(line => line.trim())
  return lines.length > 1 ? lines.flatMap(line => segmentsFor(kind, elements, line)) : []
}

// A rewritten paragraph can retain its introductory label even when its
// original text no longer matches. Require a unique label in the source.
function revisedParagraph(quote, elements, text) {
  if (!quote.review) return []
  const label = text.trim().match(/^[^:：\n]{8,80}[:：](?=\s)/u)?.[0]
  if (!label) return []

  const matches = elements.flatMap(element => {
    const body = bodyOf(quote.kind, element)
    if (!body) return []
    const paragraphs = [...body.querySelectorAll('p, li, h1, h2, h3, h4, h5, h6')]
    // Single-line comments are rendered without a paragraph wrapper.
    if (quote.kind === 'comment' && !body.querySelector(`:not(${INLINE_COMMENT_TAGS})`)) paragraphs.push(body)
    const matchesByStart = new Map()
    for (const paragraph of paragraphs) {
      const current = bodyText(paragraph).trim()
      if (!compactText(current).startsWith(compactText(label))) continue
      if (compactText(current) === compactText(label)) continue
      const range = body.ownerDocument.createRange()
      range.selectNodeContents(paragraph)
      const offsets = rangeOffsetsIn(body, range)
      // A nested paragraph follows its list item in DOM order. Prefer the
      // narrower match when both start at the same source text.
      if (offsets) matchesByStart.set(offsets.start, { element, body, ...offsets, paragraph })
    }
    return [...matchesByStart.values()]
  })
  return matches.length === 1 ? matches : []
}

// A stored range when its source text is unchanged; otherwise its text is
// looked up again in the same source, then anywhere in the quote's scope.
function rangeSegments(quote, range, doc, scope) {
  const element = sourceElement(quote.kind, range.id, doc)
  const body = bodyOf(quote.kind, element)
  const text = range.text ?? quote.text
  if (body && compactText(bodyText(body).slice(range.start, range.end)) === compactText(text)) {
    return [{ element, body, start: range.start, end: range.end }]
  }
  const own = element ? segmentsFor(quote.kind, [element], text) : []
  const exact = own.length ? own : segmentsFor(quote.kind, scope, text)
  const matches = exact.length ? exact : revisedParagraph(quote, element ? [element] : scope, text)
  return element || matches.length ? matches : null
}

// {segments, blocks}: the text to paint and the source blocks to select. No
// segments but some blocks means the text changed beyond recognition — the
// block alone is selected. No blocks means the source is not on the page.
export function resolveQuote(quote, doc = document) {
  const ranges = quote.ranges || []
  const scope = scopeElements(quote, doc)
  const anchored = uniqueElements(ranges.map(range => sourceElement(quote.kind, range.id, doc)))
  const matches = ranges.map(range => rangeSegments(quote, range, doc, scope))
  if (matches.includes(null)) return { segments: [], blocks: [] }
  const exact = ranges.length ? matches.flat() : textSegments(quote.kind, scope, quote.text)
  const segments = exact.length || ranges.length ? exact : revisedParagraph(quote, scope, quote.text)
  const blocks = segments.length
    ? uniqueElements(segments.map(segment => segment.element))
    : ranges.length ? anchored : scope.slice(0, 1)
  return { segments, blocks }
}

function paint() {
  const resolved = state.quotes.map(quote => resolveQuote(quote, state.doc))
  const blocks = uniqueElements(resolved.flatMap(result => result.blocks))
  state.blocks.forEach(block => { if (!blocks.includes(block)) block.classList.remove(SOURCE_CLASS) })
  blocks.forEach(block => block.classList.add(SOURCE_CLASS))
  state.blocks = blocks

  const highlights = state.win.CSS?.highlights
  const Highlight = state.win.Highlight
  if (highlights && Highlight) {
    const ranges = resolved.flatMap(result => result.segments)
      .flatMap(({ body, start, end }) => domRangesAt(body, start, end))
    highlights.set(HIGHLIGHT_NAME, new Highlight(...ranges))
  }
  observe()
}

// Re-rendered source text (live edits, Lit updates, streamed messages)
// replaces the text nodes the highlight points at, so paint again.
function observe() {
  const { win, doc } = state
  const Observer = win.MutationObserver
  if (!Observer || state.observer) return

  const active = state
  active.observer = new Observer((records) => {
    if (active.repaintQueued || !sourceChanged(active.blocks, records)) return
    active.repaintQueued = true
    win.requestAnimationFrame(() => {
      if (state !== active) return
      active.repaintQueued = false
      paint()
    })
  })
  active.observer.observe(doc.body, { childList: true, subtree: true, characterData: true })
}

function sourceChanged(blocks, records) {
  return blocks.length === 0 || blocks.some(block =>
    !block.isConnected || records.some(({ target }) => block.contains(target))
  )
}

export function clearQuoteSource() {
  stopPendingActivation?.()
  if (!state) return
  state.observer?.disconnect()
  state.blocks.forEach(block => block.classList.remove(SOURCE_CLASS))
  state.trigger?.classList.remove(TRIGGER_CLASS)
  state.win.CSS?.highlights?.delete(HIGHLIGHT_NAME)
  state = null
}

export function activeQuoteSource() {
  return state
}

// Select the sources of `quotes` once every requested source is on the page.
export function activateQuoteSource(quotes, { trigger = null, doc = document, win = window, scroll = true } = {}) {
  const resolved = quotes.map(quote => resolveQuote(quote, doc))
  if (!resolved.length || resolved.some(result => result.blocks.length === 0)) return false

  const blocks = uniqueElements(resolved.flatMap(result => result.blocks))
  blocks.filter(block => block.matches(ROW_SELECTOR)).forEach(block => revealCreativeRow(block, doc))

  clearQuoteSource()
  state = { quotes, trigger, doc, win, blocks: [], observer: null, repaintQueued: false }
  trigger?.classList.add(TRIGGER_CLASS)
  paint()
  const scrollTarget = resolved[0].segments[0]?.paragraph || state.blocks[0]
  if (scroll) scrollTarget?.scrollIntoView?.({ behavior: 'smooth', block: 'center' })
  return true
}

function storePending(quotes, win, commentId = null) {
  try {
    const plain = quotes.map(({ kind, text, ranges, scopeId, review }) => ({ kind, text, ranges, scopeId, review }))
    win.sessionStorage.setItem(PENDING_KEY, JSON.stringify({ quotes: plain, at: Date.now(), commentId }))
  } catch {
    // Storage unavailable (private mode): the page opens without the highlight.
  }
}

function takePending(win, commentId) {
  try {
    const raw = win.sessionStorage.getItem(PENDING_KEY)
    if (!raw) return null
    const pending = JSON.parse(raw)
    const fresh = Date.now() - pending.at <= PENDING_TTL_MS
    if (fresh && String(pending.commentId ?? '') !== String(commentId ?? '')) return null
    win.sessionStorage.removeItem(PENDING_KEY)
    return fresh ? pending.quotes : null
  } catch {
    return null
  }
}

function visit(url, win) {
  if (win.Turbo?.visit) win.Turbo.visit(url)
  else win.location.assign(url)
}

// After opening the quoted creative, highlight once its rows have rendered.
export function applyPendingQuoteSource(doc = document, win = window, commentId = null) {
  const quotes = takePending(win, commentId)
  if (!quotes?.length) return false
  if (activateQuoteSource(quotes, { doc, win })) return true

  stopPendingActivation?.()
  const Observer = win.MutationObserver
  if (!Observer) return false
  const observer = new Observer(() => activateQuoteSource(quotes, { doc, win }))
  const timer = win.setTimeout(() => stop(), PENDING_WAIT_MS)
  function stop() {
    observer.disconnect()
    win.clearTimeout(timer)
    stopPendingActivation = null
  }
  stopPendingActivation = stop
  observer.observe(doc.body, { childList: true, subtree: true })
  return false
}

function selectingWithin(element, win) {
  const selection = win.getSelection?.()
  if (!selection || selection.isCollapsed || selection.rangeCount === 0) return false
  return element.contains(selection.getRangeAt(0).commonAncestorContainer)
}

function activateMissingChatQuote(quotes, payload, { trigger, doc, win }) {
  const hasSource = id => sourceElement('comment', id, doc)
  const retry = () => activateQuoteSource(quotes, { trigger, doc, win })
  const loadHistory = () => {
    stopPendingActivation = requestQuoteHistory(quotes, trigger, win, { hasSource, retry })
  }
  const quote = quotes.find(quote => {
    const id = quote.ranges?.[0]?.id ?? quote.scopeId
    return quote.kind === 'comment' && Number(id) > 0 && !hasSource(id)
  })
  if (!quote || !payload.chatDestinationUrl) return loadHistory()

  const request = new win.AbortController()
  stopPendingActivation = () => request.abort()
  const url = new URL(payload.chatDestinationUrl, win.location.href)
  const id = quote.ranges?.[0]?.id ?? quote.scopeId
  url.searchParams.set('source_id', id)
  win.fetch(url, { signal: request.signal, headers: { Accept: 'application/json' } })
    .then(response => response.status === 200 ? response.json() : null)
    .catch(() => null)
    .then(destination => {
      if (request.signal.aborted) return
      if (!destination?.url) return loadHistory()

      storePending([quote], win, id)
      if (!visitWorkspaceCreative(destination.url, { doc, win })) visit(destination.url, win)
    })
}

function handleTrigger(event, trigger, doc, win) {
  if (selectingWithin(trigger, win)) return
  const isLink = trigger.matches('a[href]')
  if (isLink && !isPlainLinkClick(event)) return

  if (state?.trigger === trigger) {
    if (isLink) event.preventDefault()
    clearQuoteSource()
    return
  }

  const { quotes, payload } = quotesForTrigger(trigger)
  if (quotes.length === 0) return
  if (activateQuoteSource(quotes, { trigger, doc, win })) {
    if (isLink) event.preventDefault()
    return
  }

  // The source is elsewhere: open the quoted creative, then highlight there.
  clearQuoteSource()
  // The destination has its own chat, so only carry document sources across.
  const creativeQuotes = quotes.filter(quote => quote.kind === 'creative')
  if (!creativeQuotes.length || !payload.url) {
    activateMissingChatQuote(quotes, payload, { trigger, doc, win })
    return
  }
  storePending(creativeQuotes, win)
  if (!isLink) visit(payload.url, win)
}

function handleClick(event, doc, win) {
  const target = event.target instanceof win.Element ? event.target : event.target?.parentElement
  if (!target) return
  const trigger = target.closest(TRIGGER_SELECTOR)
  if (trigger) {
    handleTrigger(event, trigger, doc, win)
    return
  }
  if (target.closest('#close-comments-btn')) return
  if (state?.blocks.some(block => block.contains(target))) return
  clearQuoteSource()
}

export function installQuoteSourceHighlight(doc = document, win = window) {
  if (installed) return installed
  const onClick = event => handleClick(event, doc, win)
  const onKeydown = (event) => { if (event.key === 'Escape') clearQuoteSource() }
  const onBeforeRender = event => {
    const render = event.detail?.render
    if (!render) return clearQuoteSource()

    // A promoted frame visit fires before-render without replacing the body.
    event.detail.render = (...args) => {
      clearQuoteSource()
      return render(...args)
    }
  }
  const onBeforeFrameRender = event => {
    if (event.target.id === WORKSPACE_FRAME_ID) clearQuoteSource()
  }
  const onLoad = () => applyPendingQuoteSource(doc, win)

  // Capture: runs before Turbo's link handling and survives stopPropagation.
  doc.addEventListener('click', onClick, true)
  doc.addEventListener('keydown', onKeydown)
  doc.addEventListener('turbo:before-render', onBeforeRender)
  doc.addEventListener('turbo:before-frame-render', onBeforeFrameRender)
  doc.addEventListener('turbo:load', onLoad)

  installed = () => {
    doc.removeEventListener('click', onClick, true)
    doc.removeEventListener('keydown', onKeydown)
    doc.removeEventListener('turbo:before-render', onBeforeRender)
    doc.removeEventListener('turbo:before-frame-render', onBeforeFrameRender)
    doc.removeEventListener('turbo:load', onLoad)
    clearQuoteSource()
    installed = null
  }
  return installed
}
