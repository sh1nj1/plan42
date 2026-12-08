// Document-mode quotes: a passage selected in the creative document, sent to
// chat as a "review" (revise it) or "question" (ask about it) quote. Rows are
// flat <creative-tree-row> elements that know their parent through parent-id.

import { NON_TEXT_SELECTOR, rangeOffsetsIn } from './quote_text_ranges'

const ROW_SELECTOR = 'creative-tree-row'
const BODY_SELECTOR = '.creative-content, .creative-title-content'
const LABEL_LENGTH = 40

function rowFor(creativeId, root) {
  if (!creativeId) return null
  return root.querySelector(`${ROW_SELECTOR}[creative-id="${CSS.escape(String(creativeId))}"]`)
}

function parentIdOf(creativeId, root) {
  const row = rowFor(creativeId, root)
  const parentId = row?.getAttribute('parent-id') || row?.parentId
  return parentId ? String(parentId) : null
}

function ancestry(creativeId, root) {
  const chain = []
  const seen = new Set()
  let id = creativeId ? String(creativeId) : null
  while (id && !seen.has(id)) {
    chain.push(id)
    seen.add(id)
    id = parentIdOf(id, root)
  }
  return chain
}

// The nearest creative containing every quoted creative, so one edit scope
// covers a selection that spans rows. Rows missing from the page (the user
// navigated away) stop the walk, which falls back to the first creative.
// A quote may bring its own ancestry (ancestorIds: the creative first, then up),
// which stands in for rows the page has not loaded.
export function commonAncestorCreativeId(ids, root = document, knownChains = {}) {
  const unique = [...new Set(ids.filter(Boolean).map(String))]
  if (unique.length === 0) return null
  if (unique.length === 1) return unique[0]

  const [first, ...rest] = unique.map(id => knownChains[id] || ancestry(id, root))
  const shared = first.find(id => rest.every(chain => chain.includes(id)))
  return shared || unique[0]
}

function knownAncestry(quotes) {
  return Object.fromEntries(quotes
    .filter(q => q.ancestorIds?.length)
    .map(q => [ String(q.creativeId), q.ancestorIds.map(String) ]))
}

export function creativeQuoteTarget(quotes, root = document) {
  if (!quotes || quotes.length === 0) return null
  return {
    creativeId: commonAncestorCreativeId(quotes.map(q => q.creativeId), root, knownAncestry(quotes)),
    text: quotes[0].text,
  }
}

// Quote target fields on a comment form. A creative quote and a message quote
// are exclusive, so a creative quote drops any message quote already present.
// `quotes` are every quote of the message, stored as its quote anchors.
export function applyQuoteTarget(formData, { creativeId, commentId, text, quotes } = {}) {
  if (creativeId) {
    formData.delete('comment[quoted_comment_id]')
    formData.set('comment[quoted_creative_id]', creativeId)
    formData.set('comment[quoted_text]', text)
  } else if (commentId) {
    formData.set('comment[quoted_comment_id]', commentId)
  }
  applyQuoteAnchors(formData, quotes)
}

// Where a quote came from, stored so a click on the sent quote can highlight
// the exact passage in its source (Comment::QuoteAnchors).
// A creative quote keeps its own creative (id): a message quoting several
// slides targets their common ancestor, but each quote still reveals its slide.
export function quoteAnchor(quote) {
  return {
    kind: quote.creativeId ? 'creative' : 'comment',
    text: quote.text,
    ranges: quote.ranges || [],
    ...(quote.creativeId && { id: quote.creativeId }),
  }
}

export function applyQuoteAnchors(formData, quotes) {
  if (!quotes || quotes.length === 0) return
  formData.set('comment[quote_anchors]', JSON.stringify(quotes.map(quoteAnchor)))
}

// Offsets of the selected text in a chat message, for its quote anchor.
export function commentQuoteRanges(commentEl, range) {
  const contentEl = commentEl?.querySelector('.comment-content')
  const offsets = contentEl && range ? rangeOffsetsIn(contentEl, range) : null
  const commentId = Number(commentEl?.dataset.commentId)
  return offsets && commentId ? [{ id: commentId, ...offsets }] : []
}

// Chip prefix telling a document-mode quote apart from a message quote.
export function creativeQuoteSource(quote, prefix) {
  const source = document.createElement('span')
  source.className = 'review-quote-chip-source'
  source.textContent = `📄 ${prefix}${quote.label ? `: ${quote.label}` : ''}`
  source.title = quote.label || ''
  return source
}

export function creativeLabel(row) {
  const body = row?.querySelector(BODY_SELECTOR)
  const text = (body?.textContent || '').replace(/\s+/gu, ' ').trim()
  return text.length > LABEL_LENGTH ? `${text.slice(0, LABEL_LENGTH - 1)}…` : text
}

// Desktop only: touch devices keep their native selection UI, as in chat.
export function selectionPopupSupported(win = window) {
  return Boolean(win.matchMedia?.('(hover: hover) and (pointer: fine)').matches)
}

// The quote a selection inside `root` stands for, or null when the selection
// is not plain document text: outside row bodies, inside the inline editor,
// or on non-text UI such as buttons, media and progress.
export function quoteFromSelection(selection, root) {
  if (!selection || selection.isCollapsed || selection.rangeCount === 0) return null
  const text = selection.toString().trim()
  if (!text) return null

  const range = selection.getRangeAt(0)
  const container = range.commonAncestorContainer
  const element = container.nodeType === Node.ELEMENT_NODE ? container : container.parentElement
  if (!element || !root.contains(element)) return null
  if (element.closest('#inline-edit-form') || element.closest(NON_TEXT_SELECTOR)) return null

  const rows = [...root.querySelectorAll(ROW_SELECTOR)].filter((row) => {
    const body = row.querySelector(BODY_SELECTOR)
    return body && range.intersectsNode(body)
  })
  if (rows.length === 0) return null

  const ids = rows.map(row => row.getAttribute('creative-id') || row.creativeId).filter(Boolean)
  const creativeId = commonAncestorCreativeId(ids, root)
  if (!creativeId) return null

  // Per row, where the selection sits in its text, so the exact passage can
  // be highlighted later.
  const ranges = rows.flatMap((row) => {
    const id = Number(row.getAttribute('creative-id') || row.creativeId)
    const offsets = rangeOffsetsIn(row.querySelector(BODY_SELECTOR), range)
    return offsets && id ? [{ id, ...offsets }] : []
  })

  return { creativeId, text, label: creativeLabel(rowFor(creativeId, root) || rows[0]), ranges }
}

export function scrollToCreativeRow(creativeId, root = document) {
  const row = rowFor(creativeId, root)
  if (!row) return false
  row.scrollIntoView({ behavior: 'smooth', block: 'center' })
  row.classList.add('creative-quote-highlight')
  setTimeout(() => row.classList.remove('creative-quote-highlight'), 2000)
  return true
}

// Bring a quote chip's source into view: the document row for a creative
// quote, the chat message otherwise. beforeCommentScroll runs only when a
// message is about to be scrolled to.
export function scrollToQuoteSource(quote, beforeCommentScroll, root = document) {
  if (quote.creativeId) return scrollToCreativeRow(quote.creativeId, root)
  const commentEl = root.querySelector(`[data-comment-id="${quote.commentId}"]`)
  if (!commentEl) return false
  beforeCommentScroll?.()
  commentEl.scrollIntoView({ behavior: 'smooth', block: 'center' })
  commentEl.classList.add('comment-highlight')
  setTimeout(() => commentEl.classList.remove('comment-highlight'), 2000)
  return true
}
