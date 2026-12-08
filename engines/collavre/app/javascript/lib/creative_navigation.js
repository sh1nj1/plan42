// Where a chat goes when the user selects a quote in one of its messages.
//
// The chat (lib/quote_source_highlight) only knows which creatives a quote
// came from. The page hosting the chat decides how to show them:
//
//   - the workspace (default, no navigator registered): selects the source
//     rows in the creative tree, or opens the quoted creative when they are
//     not on the page;
//   - the slide view's chat panel (lib/slide_chat_bridge): asks the slide
//     view to go to the quoted slide and highlight the passage there.
//
// A navigator is { reveal(quotes, context) => boolean, clear() }. `reveal`
// returns false for quotes it does not handle (chat-message quotes, say);
// those fall through to the workspace behavior. `clear` ends the reveal when
// the user selects the quote again, clicks elsewhere or presses Escape.

let navigator = null

export function registerCreativeNavigator(next) {
  navigator = next
  return () => {
    if (navigator === next) navigator = null
  }
}

export function creativeNavigator() {
  return navigator
}

// The creative ids a quote points at: its anchored sources first, then the
// creative the message targets.
export function quotedCreativeIds(quotes) {
  const ids = quotes
    .filter(quote => quote.kind === 'creative')
    .flatMap(quote => [ ...(quote.ranges || []).map(range => range.id), quote.scopeId ])
    .filter(id => id !== null && id !== undefined && id !== '')
    .map(String)
  return [ ...new Set(ids) ]
}
