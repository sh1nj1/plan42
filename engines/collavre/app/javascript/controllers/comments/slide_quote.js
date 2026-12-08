// Slide chat (lib/slide_chat_bridge): quote the slide on screen in the chat
// form. A slide quote still without feedback gives way to the next slide's, so
// paging through the deck keeps one quote; slides already commented on stay
// quoted and go out together in the same message. Returning to a slide already
// quoted makes its quote the active one again, feedback restored. A part of
// the slide picked with Review / Ask takes the place of the slide's own quote
// while that has no feedback yet.
import { installReviewQuoteSuspension } from './review_quote_suspension'

const slideQuoteIds = new WeakMap()

function slideIdsOf(form) {
  const ids = slideQuoteIds.get(form) || new Set()
  slideQuoteIds.set(form, ids)
  return ids
}

// Unused slide quotes are dropped only after the new quote is in, so the store
// never goes empty in between: appendReviewQuote flushes the ordinary draft
// when the store is empty, and the empty review textarea would overwrite it.
function dropQuotes(form, quotes) {
  if (quotes.length === 0) return
  quotes.forEach(quote => form._reviewStore.remove(quote.id))
  form._renderReviewQuoteChips()
}

function activateQuote(form, quote) {
  form._reviewStore.activate(quote.id)
  form.textareaTarget.value = quote.feedback || ''
  form._renderReviewQuoteChips()
  form._updateSubmitButton()
}

// While a message is edited (its quotes set aside), slides are not quoted;
// the slide on screen is quoted again once the edit ends. Nor while a send is
// in flight: its success resets the form (dropping a quote and feedback added
// meanwhile) and its failure restores the sent quotes over them. The bridge
// quotes the slide on screen once the send settles.
function paused(form) {
  installReviewQuoteSuspension(form)
  return Boolean(form.editingId) || form._reviewStore.isSuspended || Boolean(form.sending)
}

// The slide changed while its own quote waits for feedback (live refresh):
// quote what the slide says now. A quote with feedback keeps the text that
// feedback was written about, and a picked passage is never rewritten.
function refreshUntouched(quote, ids, { text, label, ancestorIds }) {
  if (!ids.has(quote.id) || quote.feedback) return
  quote.text = text
  if (label) quote.label = label
  if (ancestorIds.length > 0) quote.ancestorIds = ancestorIds
}

export function quoteSlide(form, creativeId, text, { label = '', ancestorIds = [] } = {}) {
  if (!creativeId || !text || paused(form)) return
  const store = form._reviewStore
  store.saveTextarea(form.textareaTarget.value)

  const ids = slideIdsOf(form)
  const sameSlide = quote => String(quote.creativeId) === String(creativeId)
  const unused = store.quotes.filter(quote => ids.has(quote.id) && !quote.feedback && !sameSlide(quote))

  const existing = store.quotes.find(sameSlide)
  if (existing) {
    refreshUntouched(existing, ids, { text, label, ancestorIds })
    dropQuotes(form, unused)
    return activateQuote(form, existing)
  }

  form.appendReviewQuote(null, text, { type: 'review', creativeId, label, ancestorIds })
  ids.add(store.quotes[store.quotes.length - 1].id)
  dropQuotes(form, unused)
}

export function quoteSlideSelection(form, creativeId, text, { label = '', ancestorIds = [], kind = 'review', ranges = [] } = {}) {
  if (!creativeId || !text || paused(form)) return
  const store = form._reviewStore
  store.saveTextarea(form.textareaTarget.value)

  const sameSlide = quote => String(quote.creativeId) === String(creativeId)
  const ids = slideIdsOf(form)
  const unused = store.quotes.filter(quote => ids.has(quote.id) && !quote.feedback && sameSlide(quote))
  unused.forEach(quote => ids.delete(quote.id))

  // Picking the same passage again reuses its quote, as the action just chosen.
  const existing = store.quotes.find(quote => !unused.includes(quote) && sameSlide(quote) && quote.text === text)
  if (existing && existing.type !== kind) store.toggleType(existing.id)
  if (existing) {
    dropQuotes(form, unused)
    return activateQuote(form, existing)
  }

  form.appendReviewQuote(null, text, { type: kind, creativeId, label, ancestorIds, ranges })
  dropQuotes(form, unused)
}
