// A passage selected in a chat message is asked about and revised in the
// inline thread of its block (controllers/inline_threads_controller), not
// from the main chat.

import { commentQuoteRanges } from './creative_quote'

// Where a selection sits in its message: its text offsets, for the quote
// anchor, and the node it starts in, which names its block.
export function selectionQuote(commentEl, range) {
  return { ranges: commentQuoteRanges(commentEl, range), node: range.startContainer }
}

// Hand the passage to the message's threads (`controller`: its comment
// controller). false for a message that carries none (private, system) or a
// selection in no block: those are still quoted through the chat input.
export function quoteInThread(controller, quote) {
  const threads = controller.application.getControllerForElementAndIdentifier(controller.element, 'inline-threads')
  return Boolean(threads?.quoteSelection(quote))
}
