import { compactText, bodyText, rangeOffsetsIn } from './quote_text_ranges'

const INLINE_COMMENT_TAGS = 'a, abbr, b, bdi, bdo, cite, code, del, em, i, img, ins, kbd, mark, q, s, samp, small, span, strong, sub, sup, time, u, var, wbr'

// A rewritten paragraph can retain its introductory label even when its
// original text no longer matches. Require a unique label in the source.
export function revisedParagraph(quote, sources, text) {
  if (!quote.review) return []
  const label = text.trim().match(/^[^:：\n]{8,80}[:：](?=\s)/u)?.[0]
  if (!label) return []

  const matches = sources.flatMap(({ element, body }) => {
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
