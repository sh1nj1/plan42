// The quote to highlight once a page opened for it has rendered its source
// (lib/quote_source_highlight), kept in sessionStorage across the visit.

export const PENDING_KEY = 'collavre:pending-quote-source'
const PENDING_TTL_MS = 30000

export function storePending(quotes, win, commentId = null) {
  try {
    const plain = quotes.map(({ kind, text, ranges, scopeId }) => ({ kind, text, ranges, scopeId }))
    win.sessionStorage.setItem(PENDING_KEY, JSON.stringify({ quotes: plain, at: Date.now(), commentId }))
  } catch {
    // Storage unavailable (private mode): the page opens without the highlight.
  }
}

export function takePending(win, commentId) {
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
