// Blocks of a rendered chat message that can carry an inline thread, and the
// keys that tie a thread to its block.
//
// A key is "<path>:<hash>": the block's position in the rendered markdown
// ("ul1/li2", "p3", "table1/tr2") and a hash of its text. Both halves are kept
// so a thread survives an edit of the message: the same text elsewhere is
// found by hash, an edited block in place by path.

export const UI_CLASS = 'inline-thread-ui'

// The anchor of a thread on the message as a whole — the conversation a
// document quote opens (Comment::InlineThread::MESSAGE_ANCHOR).
export const MESSAGE_KEY = 'message:00000000'

export function messageBlock(content) {
  return { element: content, path: 'message', hash: '00000000', text: '', key: MESSAGE_KEY, whole: true }
}

const SKIPPED = `button, input, select, textarea, .${UI_CLASS}`
const LISTS = new Set(['ul', 'ol'])
const SIMPLE_TAG = /^[a-z0-9]+$/

// FNV-1a, 32 bit, as 8 hex digits.
export function hashText(text) {
  let hash = 0x811c9dc5
  for (let i = 0; i < text.length; i++) {
    hash ^= text.charCodeAt(i)
    hash = Math.imul(hash, 0x01000193)
  }
  return (hash >>> 0).toString(16).padStart(8, '0')
}

// The block's own text: no UI, and for a list item none of its nested lists
// (their items are blocks of their own).
export function blockText(block) {
  const walker = block.ownerDocument.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      const parent = node.parentElement
      if (parent.closest(SKIPPED) && block.contains(parent.closest(SKIPPED))) return NodeFilter.FILTER_REJECT
      const list = block.tagName === 'LI' && parent.closest('ul, ol')
      return list && list !== block.parentElement && block.contains(list)
        ? NodeFilter.FILTER_REJECT
        : NodeFilter.FILTER_ACCEPT
    },
  })
  let text = ''
  while (walker.nextNode()) text += walker.currentNode.data
  return text.replace(/\s+/gu, ' ').trim()
}

function push(blocks, element, path) {
  const text = blockText(element)
  if (!text) return
  const hash = hashText(text)
  blocks.push({ element, path, hash, text, key: `${path}:${hash}` })
}

function tagged(container, visit) {
  const counts = {}
  for (const element of container.children) {
    const tag = element.tagName.toLowerCase()
    if (element.classList.contains(UI_CLASS) || !SIMPLE_TAG.test(tag)) continue
    counts[tag] = (counts[tag] || 0) + 1
    visit(element, tag, `${tag}${counts[tag]}`)
  }
}

function walkList(blocks, list, path) {
  tagged(list, (item, tag, name) => {
    if (tag !== 'li') return
    push(blocks, item, `${path}/${name}`)
    tagged(item, (child, childTag, childName) => {
      if (LISTS.has(childTag)) walkList(blocks, child, `${path}/${name}/${childName}`)
    })
  })
}

function walkTable(blocks, table, path) {
  const rows = table.querySelectorAll('tbody > tr')
  rows.forEach((row, index) => push(blocks, row, `${path}/tr${index + 1}`))
}

// Inline markdown (a single line) renders as bare text and inline elements.
function inlineOnly(content) {
  return Array.from(content.childNodes).some(node => node.nodeType === 3 && node.data.trim())
}

// [{ element, path, hash, text, key }] in document order. A message rendered
// without block markup (a single line) is one block: the content itself.
export function collectBlocks(content) {
  const blocks = []
  if (inlineOnly(content)) {
    push(blocks, content, 'p1')
    return blocks
  }

  tagged(content, (element, tag, name) => {
    if (LISTS.has(tag)) return walkList(blocks, element, name)

    const table = tag === 'table' ? element : element.querySelector(':scope > table')
    if (table) return walkTable(blocks, table, name)

    push(blocks, element, name)
  })
  return blocks
}

// The block an anchor points at now: the same key, else the only block with
// the same text, else the block at the same path. null when it is gone.
export function resolveAnchor(anchor, blocks) {
  const exact = blocks.find(block => block.key === anchor)
  if (exact) return exact

  const [path, hash] = String(anchor).split(':')
  const sameText = blocks.filter(block => block.hash === hash)
  if (sameText.length === 1) return sameText[0]

  return blocks.find(block => block.path === path) || null
}

// A thread is the comments sharing a root (the id of its first comment).
export function threadOf(comment) {
  return comment.dataset.inlineRoot || comment.dataset.commentId
}

export function byAge(comments) {
  return comments.slice().sort((a, b) => Number(a.dataset.commentId) - Number(b.dataset.commentId))
}

// thread → the anchor of its newest comment. After an edit of the message a
// follow-up carries the block's new key while the earlier comments keep the
// old one; the newest is the one that still finds the block.
export function threadAnchors(comments) {
  const anchors = new Map()
  byAge(comments).forEach(comment => anchors.set(threadOf(comment), comment.dataset.inlineAnchor))
  return anchors
}
