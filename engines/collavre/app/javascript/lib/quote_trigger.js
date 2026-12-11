import { compactText } from './quote_text_ranges'

const ITEM_SELECTOR = '.comment-has-quote-source'
export const TRIGGER_SELECTOR = [
  `${ITEM_SELECTOR} .comment-content blockquote`,
  `${ITEM_SELECTOR} .comment-quoted-block`,
  `${ITEM_SELECTOR} .comment-creative-quote-source`,
].join(', ')

// The quote trigger a click landed on. A blockquote written inside an inline
// thread sits in the message's content without being one of its quotes.
export function triggerAt(target) {
  const trigger = target.closest(TRIGGER_SELECTOR)
  return trigger?.tagName === 'BLOCKQUOTE' && trigger.closest('.inline-thread-ui') ? null : trigger
}

const COMMENT_BODY_SELECTOR = '.comment-content'
const QUESTION_MARK = /^\s*❓\s*/u

function topBlockquotes(content) {
  return [...content.querySelectorAll('blockquote')].filter((quote) => {
    const outer = quote.parentElement.closest('blockquote')
    return !outer || !content.contains(outer)
  })
}

function quoteText(element) {
  return element.textContent.replace(QUESTION_MARK, '').trim()
}

function payloadOf(item) {
  try {
    return JSON.parse(item.dataset.quoteSource || '{}')
  } catch {
    return {}
  }
}

// The quotes a trigger stands for: its own quote for a blockquote, every
// quote of the message for the source link or the legacy quoted block.
export function quotesForTrigger(trigger) {
  const item = trigger.closest(ITEM_SELECTOR)
  if (!item) return { quotes: [], payload: {} }
  const payload = payloadOf(item)
  const kind = payload.creativeId ? 'creative' : 'comment'
  const scopeId = payload.creativeId || payload.commentId
  const anchors = (payload.anchors || []).map(anchor => ({
    ...anchor,
    ...(payload.review && { review: true }),
    scopeId: anchor.kind === kind ? (anchor.id ?? scopeId) : null,
  }))
  const legacy = text => ({ kind, text, ranges: [], scopeId, ...(payload.review && { review: true }) })

  if (trigger.tagName === 'BLOCKQUOTE') {
    const content = trigger.closest(COMMENT_BODY_SELECTOR)
    const text = quoteText(trigger)
    const positional = anchors[topBlockquotes(content).indexOf(trigger)]
    const matchesText = candidate => compactText(candidate?.text || '') === compactText(text)
    const anchor = matchesText(positional) ? positional : anchors.find(matchesText) || positional
    return { quotes: [anchor || legacy(text)], payload }
  }

  if (anchors.length) return { quotes: anchors, payload }
  const firstQuote = item.querySelector(`${COMMENT_BODY_SELECTOR} blockquote`)
  const text = payload.text || (firstQuote ? quoteText(firstQuote) : '')
  return { quotes: text ? [legacy(text)] : [], payload }
}
