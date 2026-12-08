// Slide chat (lib/slide_chat_bridge): quote the slide on screen in the chat
// form. A slide quote still without feedback gives way to the next slide's, so
// paging through the deck keeps one quote; slides already commented on stay
// quoted and go out together in the same message.
const slideQuoteIds = new WeakMap()

export function quoteSlide(form, creativeId, text, { label = '' } = {}) {
  if (!creativeId || !text) return
  const store = form._reviewStore
  store.saveActiveFeedback(form.textareaTarget.value)
  if (store.quotes.some(quote => String(quote.creativeId) === String(creativeId))) return

  const ids = slideQuoteIds.get(form) || new Set()
  slideQuoteIds.set(form, ids)
  store.quotes
    .filter(quote => ids.has(quote.id) && !quote.feedback)
    .forEach(quote => store.remove(quote.id))

  form.appendReviewQuote(null, text, { type: 'review', creativeId, label })
  ids.add(store.quotes[store.quotes.length - 1].id)
}
