// Slide chat (lib/slide_chat_bridge): quote the slide on screen in the chat
// form. A slide quote still without feedback gives way to the next slide's, so
// paging through the deck keeps one quote; slides already commented on stay
// quoted and go out together in the same message. Returning to a slide already
// quoted makes its quote the active one again, feedback restored.
const slideQuoteIds = new WeakMap()

function slideIdsOf(form) {
  const ids = slideQuoteIds.get(form) || new Set()
  slideQuoteIds.set(form, ids)
  return ids
}

function activateQuote(form, quote) {
  form._reviewStore.activate(quote.id)
  form.textareaTarget.value = quote.feedback || ''
  form._renderReviewQuoteChips()
  form._updateSubmitButton()
}

export function quoteSlide(form, creativeId, text, { label = '', ancestorIds = [] } = {}) {
  if (!creativeId || !text) return
  const store = form._reviewStore
  store.saveTextarea(form.textareaTarget.value)

  const ids = slideIdsOf(form)
  const sameSlide = quote => String(quote.creativeId) === String(creativeId)
  store.quotes
    .filter(quote => ids.has(quote.id) && !quote.feedback && !sameSlide(quote))
    .forEach(quote => store.remove(quote.id))

  const existing = store.quotes.find(sameSlide)
  if (existing) return activateQuote(form, existing)

  form.appendReviewQuote(null, text, { type: 'review', creativeId, label, ancestorIds })
  ids.add(store.quotes[store.quotes.length - 1].id)
}
