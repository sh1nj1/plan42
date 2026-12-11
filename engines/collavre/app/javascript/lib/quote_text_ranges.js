// Text offsets of a quote inside a source body (a creative row's content or a
// chat message's content). Offsets count only document text: UI inside the
// body (buttons, inputs, media, progress) is skipped, so they stay stable when
// such UI is added around the text.

export const NON_TEXT_SELECTOR = 'button, input, select, textarea, img, video, audio, .creative-progress-area, .inline-thread-ui'

const WHITESPACE = /\s/u

export function textNodesIn(body) {
  if (!body) return []
  const doc = body.ownerDocument
  const walker = doc.createTreeWalker(body, NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      const skipped = node.parentElement?.closest(NON_TEXT_SELECTOR)
      return skipped && body.contains(skipped) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    },
  })
  const nodes = []
  while (walker.nextNode()) nodes.push(walker.currentNode)
  return nodes
}

export function bodyText(body) {
  return textNodesIn(body).map(node => node.data).join('')
}

export function compactText(text) {
  return String(text || '').replace(/\s+/gu, '')
}

// [from, to] of a text node covered by `range`; empty when it is not.
function coveredSpan(node, range) {
  if (!range.intersectsNode(node)) return [0, 0]
  const from = node === range.startContainer ? range.startOffset : 0
  const to = node === range.endContainer ? range.endOffset : node.length
  return [from, to]
}

// {start, end, text} of the part of `range` inside `body`, trimmed of
// surrounding whitespace; null when the range covers no text of the body.
export function rangeOffsetsIn(body, range) {
  let pos = 0
  let start = null
  let end = null
  let text = ''
  for (const node of textNodesIn(body)) {
    const [from, to] = coveredSpan(node, range)
    if (to > from) {
      start ??= pos + from
      end = pos + to
    }
    text += node.data
    pos += node.length
  }
  if (start === null) return null
  while (start < end && WHITESPACE.test(text[start])) start++
  while (end > start && WHITESPACE.test(text[end - 1])) end--
  return end > start ? { start, end, text: text.slice(start, end) } : null
}

// DOM ranges covering [start, end) of the body text, one per text node so
// skipped UI between them is never painted. Empty when out of bounds.
export function domRangesAt(body, start, end) {
  const nodes = textNodesIn(body)
  const total = nodes.reduce((sum, node) => sum + node.length, 0)
  if (!(start >= 0 && end > start && end <= total)) return []

  const ranges = []
  let pos = 0
  for (const node of nodes) {
    const next = pos + node.length
    const from = Math.max(start, pos)
    const to = Math.min(end, next)
    if (to > from) {
      const range = body.ownerDocument.createRange()
      range.setStart(node, from - pos)
      range.setEnd(node, to - pos)
      ranges.push(range)
    }
    pos = next
  }
  return ranges
}

// Where `text` sits across `bodies` (searched as one text, in the given
// order), ignoring whitespace so line breaks and spacing from the selection
// do not matter: [{body, start, end}] per body it covers, or [] when absent.
export function findTextIn(bodies, text) {
  const needle = compactText(text)
  if (!needle) return []

  let haystack = ''
  const positions = []
  bodies.forEach((body, index) => {
    const content = bodyText(body)
    for (let offset = 0; offset < content.length; offset++) {
      if (WHITESPACE.test(content[offset])) continue
      haystack += content[offset]
      positions.push([index, offset])
    }
  })

  const at = haystack.indexOf(needle)
  if (at < 0) return []

  const segments = []
  for (let i = at; i < at + needle.length; i++) {
    const [index, offset] = positions[i]
    const last = segments[segments.length - 1]
    if (last && last.index === index) {
      last.end = offset + 1
    } else {
      segments.push({ index, body: bodies[index], start: offset, end: offset + 1 })
    }
  }
  return segments.map(({ body, start, end }) => ({ body, start, end }))
}
