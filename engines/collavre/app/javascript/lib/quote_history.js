// Page backwards without replacing the message that contains the clicked quote.
export function requestQuoteHistory(quotes, trigger, win, { hasSource, retry }) {
  const sourceIds = quotes.filter(quote => quote.kind === 'comment').flatMap(quote =>
    quote.ranges?.length ? quote.ranges.map(range => range.id) : [quote.scopeId]
  )
  const missingIds = sourceIds.filter(id => Number(id) > 0 && !hasSource(id))
  if (!missingIds.length) return null

  const request = new win.AbortController()
  const finish = () => request.abort()
  const unhandled = trigger.dispatchEvent(new win.CustomEvent('quote-source:load-history', {
    bubbles: true,
    cancelable: true,
    detail: { oldestId: Math.min(...missingIds), signal: request.signal, retry, finish },
  }))
  return unhandled ? null : finish
}

export async function loadQuoteHistory(event) {
  event.preventDefault()
  const { oldestId, signal, retry, finish } = event.detail
  const context = this.paginationRequestContext()
  const isPending = () => !signal.aborted && event.target.isConnected &&
    this.isCurrentPaginationContext(context)

  try {
    while (isPending() && this.getMinId() > oldestId) {
      const loaded = await this.loadOlderComments()
      if (!loaded || !isPending()) return
      if (retry()) return
    }
  } catch (error) {
    console.warn('Failed to load quoted chat history', error)
  } finally {
    finish()
  }
}
