/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { quotesForTrigger } from '../quote_trigger'
import { renderCommentMarkdown } from '../utils/markdown'
import ListController from '../../controllers/comments/list_controller'
import { registerCreativeNavigator } from '../creative_navigation'
import {
  HIGHLIGHT_NAME,
  PENDING_KEY,
  SOURCE_CLASS,
  TRIGGER_CLASS,
  activateQuoteSource,
  activeQuoteSource,
  applyPendingQuoteSource,
  clearQuoteSource,
  installQuoteSourceHighlight,
  resolveQuote,
} from '../quote_source_highlight'

class FakeHighlight {
  constructor(...ranges) {
    this.ranges = ranges
  }
}

// 1
// ├─ 2  "Alpha beta gamma"
// └─ 3  "Delta epsilon"
// 9     "Elsewhere" (separate root)
const TREE = `
  <creative-tree-row creative-id="1"><div class="creative-title-content">Doc title</div></creative-tree-row>
  <creative-tree-row creative-id="2" parent-id="1"><div class="creative-content">Alpha <b>beta</b> gamma</div>
    <button class="creative-toggle-btn">▶</button></creative-tree-row>
  <creative-tree-row creative-id="3" parent-id="1"><div class="creative-content">Delta epsilon</div></creative-tree-row>
  <creative-tree-row creative-id="9"><div class="creative-content">Elsewhere</div></creative-tree-row>
  <div class="comment-item" data-comment-id="50"><div class="comment-content">Agent said hello there</div></div>
`

let uninstall
let highlights

function message(payload, html) {
  const item = document.createElement('div')
  item.className = 'comment-item comment-has-quote-source'
  item.dataset.commentId = '70'
  if (payload !== undefined) item.dataset.quoteSource = typeof payload === 'string' ? payload : JSON.stringify(payload)
  item.innerHTML = html
  document.body.appendChild(item)
  return item
}

const row = id => document.querySelector(`creative-tree-row[creative-id="${id}"]`)
const painted = () => highlights.get(HIGHLIGHT_NAME)?.ranges.map(range => range.toString())
const click = element => element.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))

beforeEach(() => {
  document.body.innerHTML = TREE
  highlights = new Map()
  window.CSS = { escape: value => String(value).replace(/["\\]/g, '\\$&'), highlights }
  window.Highlight = FakeHighlight
  Element.prototype.scrollIntoView = jest.fn()
  jest.spyOn(window, 'requestAnimationFrame').mockImplementation((cb) => { cb(0); return 1 })
  window.sessionStorage.clear()
  uninstall = installQuoteSourceHighlight()
})

afterEach(() => {
  uninstall()
  jest.restoreAllMocks()
  window.getSelection().removeAllRanges()
  delete window.Turbo
  delete window.Highlight
  delete Element.prototype.scrollIntoView
})

describe('quotesForTrigger', () => {
  const anchors = [
    { kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10, text: 'beta' }] },
    { kind: 'creative', text: 'Delta', ranges: [{ id: 3, start: 0, end: 5, text: 'Delta' }] },
  ]

  test('a blockquote stands for the anchor with its text', () => {
    const item = message({ creativeId: 1, anchors }, '<div class="comment-content"><blockquote>Delta</blockquote></div>')
    expect(quotesForTrigger(item.querySelector('blockquote')).quotes)
      .toEqual([{ ...anchors[1], scopeId: 1 }])
  })

  test('identical blockquotes use their respective anchors', () => {
    const duplicates = [anchors[0], { ...anchors[0], ranges: [{ id: 3, start: 10, end: 14 }] }]
    const item = message({ creativeId: 1, anchors: duplicates },
      '<div class="comment-content"><blockquote>beta</blockquote><blockquote>❓ beta</blockquote></div>')
    const quotes = [...item.querySelectorAll('blockquote')].map(trigger => quotesForTrigger(trigger).quotes[0])
    expect(quotes.map(quote => quote.ranges)).toEqual(duplicates.map(anchor => anchor.ranges))
  })

  test('falls back to the blockquote position when the text differs', () => {
    const item = message({ creativeId: 1, anchors },
      '<div class="comment-content"><blockquote>x</blockquote><blockquote>❓ other<blockquote>inner</blockquote></blockquote></div>')
    const [, second] = item.querySelectorAll('.comment-content > blockquote')
    expect(quotesForTrigger(second).quotes[0].text).toBe('Delta')
    // A nested quote is not one of the message's quotes: legacy lookup by its text.
    expect(quotesForTrigger(item.querySelector('blockquote blockquote')).quotes[0])
      .toEqual({ kind: 'creative', text: 'inner', ranges: [], scopeId: 1 })
  })

  test('a message without anchors looks its quote up by text', () => {
    const item = message({ commentId: 50, anchors: [] }, '<div class="comment-content"><blockquote>❓ hello</blockquote></div>')
    expect(quotesForTrigger(item.querySelector('blockquote')).quotes)
      .toEqual([{ kind: 'comment', text: 'hello', ranges: [], scopeId: 50 }])
  })

  test('the source link stands for every quote of the message', () => {
    const item = message({ creativeId: 1, anchors: [...anchors, { kind: 'comment', text: 'hi', ranges: [] }] },
      '<a class="comment-creative-quote-source" href="/creatives/1">src</a>')
    const { quotes } = quotesForTrigger(item.querySelector('a'))
    expect(quotes.map(quote => [quote.text, quote.scopeId])).toEqual([['beta', 1], ['Delta', 1], ['hi', null]])
  })

  test('a creative anchor that names its own creative is scoped to it, not the message target', () => {
    const item = message({ creativeId: 1, anchors: [
      { kind: 'creative', text: 'Slide A', ranges: [], id: 2 },
      { kind: 'creative', text: 'Slide B', ranges: [], id: 3 },
    ] }, '<div class="comment-content"><blockquote>Slide A</blockquote><blockquote>Slide B</blockquote></div>')
    const [first, second] = item.querySelectorAll('blockquote')
    expect(quotesForTrigger(first).quotes[0].scopeId).toBe(2)
    expect(quotesForTrigger(second).quotes[0].scopeId).toBe(3)
  })

  test('a legacy source link uses the stored text, else the first quote', () => {
    const stored = message({ creativeId: 1, text: 'gamma' }, '<a class="comment-creative-quote-source" href="/c">s</a>')
    expect(quotesForTrigger(stored.querySelector('a')).quotes[0].text).toBe('gamma')

    const quoted = message({ creativeId: 1 },
      '<a class="comment-creative-quote-source" href="/c">s</a><div class="comment-content"><blockquote>Delta</blockquote></div>')
    expect(quotesForTrigger(quoted.querySelector('a')).quotes[0].text).toBe('Delta')

    const bare = message({ creativeId: 1 }, '<a class="comment-creative-quote-source" href="/c">s</a>')
    expect(quotesForTrigger(bare.querySelector('a')).quotes).toEqual([])
  })

  test('no message or an unreadable payload yields nothing', () => {
    const loose = document.createElement('blockquote')
    expect(quotesForTrigger(loose)).toEqual({ quotes: [], payload: {} })

    const broken = message('{not json', '<a class="comment-creative-quote-source" href="/c">s</a>')
    expect(quotesForTrigger(broken.querySelector('a'))).toEqual({ quotes: [], payload: {} })
    const empty = message(undefined, '<a class="comment-creative-quote-source" href="/c">s</a>')
    expect(quotesForTrigger(empty.querySelector('a')).payload).toEqual({})
  })
})

describe('resolveQuote', () => {
  const texts = ({ segments }) => segments.map(({ body, start, end }) => body.textContent.slice(start, end))

  test('uses stored offsets while the source text is unchanged', () => {
    const result = resolveQuote({ kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10, text: 'beta' }] })
    expect(texts(result)).toEqual(['beta'])
    expect(result.blocks).toEqual([row('2')])
  })

  test('a range without its own text checks the quote text', () => {
    const result = resolveQuote({ kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10 }] })
    expect(texts(result)).toEqual(['beta'])
  })

  test('re-finds text that moved within its block, then elsewhere in the scope', () => {
    const moved = resolveQuote({ kind: 'creative', text: 'gamma', ranges: [{ id: 2, start: 0, end: 5, text: 'gamma' }], scopeId: 1 })
    expect(texts(moved)).toEqual(['gamma'])

    const other = resolveQuote({ kind: 'creative', text: 'Delta', ranges: [{ id: 2, start: 0, end: 5, text: 'Delta' }], scopeId: 1 })
    expect(texts(other)).toEqual(['Delta'])
    expect(other.blocks).toEqual([row('3')])

    const gone = resolveQuote({ kind: 'creative', text: 'x', ranges: [{ id: 404, start: 0, end: 1, text: 'Delta' }], scopeId: 1 })
    expect(gone.blocks).toEqual([row('3')])
  })

  test('selects the block alone when its text is gone', () => {
    const result = resolveQuote({ kind: 'creative', text: 'zeta', ranges: [{ id: 3, start: 0, end: 4, text: 'zeta' }], scopeId: 1 })
    expect(result.segments).toEqual([])
    expect(result.blocks).toEqual([row('3')])
  })

  test('a legacy quote searches the subtree, line by line across rows', () => {
    const result = resolveQuote({ kind: 'creative', text: 'gamma\n▶\nDelta', ranges: [], scopeId: 1 })
    expect(texts(result)).toEqual(['gamma', 'Delta'])
    expect(result.blocks).toEqual([row('2'), row('3')])

    const single = resolveQuote({ kind: 'creative', text: 'missing', ranges: [], scopeId: 1 })
    expect(single).toEqual({ segments: [], blocks: [row('1')] })
  })

  test('comment sources resolve inside the message content', () => {
    const result = resolveQuote({ kind: 'comment', text: 'hello', ranges: [], scopeId: 50 })
    expect(texts(result)).toEqual(['hello'])
    expect(result.blocks).toEqual([document.querySelector('[data-comment-id="50"]')])
    expect(resolveQuote({ kind: 'comment', text: 'hello', ranges: [], scopeId: 404 }).blocks).toEqual([])
    // A message quote inside a document review has no message target to fall back to.
    expect(resolveQuote({ kind: 'comment', text: 'hello', ranges: [], scopeId: null }).blocks).toEqual([])
  })

  test('nothing on the page means no blocks', () => {
    expect(resolveQuote({ kind: 'creative', text: 'x', ranges: [] }).blocks).toEqual([])
    expect(resolveQuote({ kind: 'creative', text: 'x', ranges: [{ id: 404, start: 0, end: 1 }] }).blocks).toEqual([])
  })
})

describe('clicking a quote', () => {
  const anchor = { kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10, text: 'beta' }] }
  let item
  let quote

  beforeEach(() => {
    item = message({ creativeId: 2, anchors: [anchor], url: '/creatives/2' },
      '<div class="comment-content"><blockquote>beta</blockquote><p>please fix</p></div>')
    quote = item.querySelector('blockquote')
  })

  test('selects the source block and keeps the exact passage highlighted', () => {
    click(quote)

    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)
    expect(quote.classList.contains(TRIGGER_CLASS)).toBe(true)
    expect(painted()).toEqual(['beta'])
    expect(row('2').scrollIntoView).toHaveBeenCalledWith({ behavior: 'smooth', block: 'center' })
    expect(activeQuoteSource().trigger).toBe(quote)
  })

  test.each(['legacy', 'anchored'])('highlights the revised creative paragraph for a %s review', (type) => {
    const old = '반복 확인 대신 이벤트로 깨우기: 이전 설명입니다.'
    const revised = '반복 확인 대신 이벤트로 깨우기: 병합 충돌과 CI 체크 실패에도 대응합니다.'
    const paragraph = document.createElement('p')
    paragraph.textContent = revised
    row('2').querySelector('.creative-content').append(paragraph)
    const anchors = type === 'anchored'
      ? [{ kind: 'creative', text: old, ranges: [{ id: 2, start: 0, end: old.length, text: old }] }]
      : []
    item = message({ creativeId: 2, review: true, anchors }, `<div class="comment-content"><blockquote>${old}</blockquote></div>`)

    click(item.querySelector('blockquote'))

    expect(painted()).toEqual([revised])
    expect(row('2').scrollIntoView).toHaveBeenCalledWith({ behavior: 'smooth', block: 'center' })
  })

  test.each([
    ['Release status: **deployed** today.', 'Release status: deployed today.'],
    ['Release status: **deployed** today.\n\nUnrelated paragraph.', 'Release status: deployed today.'],
    ['- Release status: **deployed** today.\n\n- Unrelated item.', 'Release status: deployed today.'],
    ['- Release status: deployed today.\n\n- Release status: rolled back.', ''],
    ['<pre>Release status: deployed today.</pre>', ''],
  ])('highlights the revised comment paragraph in %s', (markdown, expected) => {
    const source = document.querySelector('[data-comment-id="50"] .comment-content')
    source.innerHTML = renderCommentMarkdown(markdown)
    item = message({ commentId: 50, review: true },
      '<div class="comment-content"><blockquote>Release status: waiting for approval.</blockquote></div>')

    click(item.querySelector('blockquote'))

    expect(painted().join('')).toBe(expected)
  })

  test.each([
    [false, 'Release status: deployed.'],
    [true, 'Release status: deployed.</p><p>Release status: rolled back.'],
    [true, 'The quoted paragraph was removed.'],
  ])('avoids guessing a revised paragraph (review=%s, content=%s)', (review, content) => {
    row('2').querySelector('.creative-content').innerHTML = `<p>${content}</p>`
    item = message({ creativeId: 2, review },
      '<div class="comment-content"><blockquote>Release status: waiting for approval.</blockquote></div>')

    click(item.querySelector('blockquote'))

    expect(painted()).toEqual([])
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)
  })

  test.each(['document', 'workspace'])('centers the quoted line in the %s scroll area', (layout) => {
    const source = row('2')
    const scroller = document.createElement(layout === 'workspace' ? 'main' : 'div')
    const shell = document.createElement('div')
    shell.className = 'creative-workspace-shell'
    shell.append(scroller)
    document.body.append(shell)
    scroller.append(source)
    if (layout === 'document') {
      Object.defineProperty(document, 'scrollingElement', { configurable: true, value: scroller })
    }
    Object.defineProperties(scroller, {
      clientHeight: { value: 400 },
      scrollHeight: { value: 1200 },
      clientTop: { value: 2 },
      scrollBy: { value: jest.fn() },
    })
    scroller.getBoundingClientRect = () => ({ top: 48 })
    Range.prototype.getClientRects = jest.fn(function () {
      expect(this.toString()).toBe('beta')
      return [{ top: 740, height: 20 }]
    })

    try {
      click(quote)

      const viewportTop = layout === 'workspace' ? 50 : 0
      expect(scroller.scrollBy).toHaveBeenCalledWith({ top: 550 - viewportTop, behavior: 'smooth' })
      expect(source.scrollIntoView).not.toHaveBeenCalled()
      expect(painted()).toEqual(['beta'])
    } finally {
      delete Range.prototype.getClientRects
      if (layout === 'document') delete document.scrollingElement
    }
  })

  test('the passage a thread message was started from is highlighted in its message', () => {
    const anchors = [{ kind: 'comment', text: 'hello', ranges: [{ id: 50, start: 11, end: 16, text: 'hello' }] }]
    const source = document.querySelector('.comment-item[data-comment-id="50"]')
    source.classList.add('comment-has-quote-source')
    source.dataset.quoteSource = JSON.stringify({ creativeId: 1, anchors: [] })
    source.querySelector('.comment-content').insertAdjacentHTML('beforeend', `
      <div class="inline-thread-ui inline-thread-panel">
        <div class="inline-thread-comment comment-has-quote-source"
             data-quote-source='${JSON.stringify({ commentId: 50, text: 'Agent said hello there', anchors })}'>
          <button type="button" class="comment-quoted-block inline-thread-quote">hello</button>
          <div class="inline-thread-content"><blockquote>said</blockquote></div>
        </div>
      </div>`)

    click(source.querySelector('.inline-thread-quote'))
    expect(painted()).toEqual(['hello'])
    expect(source.classList).toContain(SOURCE_CLASS)

    // A blockquote written in the thread is not one of the message's quotes.
    click(source.querySelector('.inline-thread-content blockquote'))
    expect(activeQuoteSource().trigger).toBe(source.querySelector('.inline-thread-quote'))
  })

  test('clicking the same quote again clears it', () => {
    click(quote)
    click(quote)

    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(false)
    expect(quote.classList.contains(TRIGGER_CLASS)).toBe(false)
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
    expect(activeQuoteSource()).toBeNull()
  })

  test('clicking inside the source keeps it; another block clears it', () => {
    click(quote)
    click(row('2').querySelector('b'))
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)

    click(row('3').querySelector('.creative-content'))
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(false)
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
  })

  test('closing the chat leaves the document passage highlighted until another block is selected', () => {
    const popup = document.createElement('div')
    popup.id = 'comments-popup'
    popup.innerHTML = '<button id="close-comments-btn"><span>Close</span></button>'
    popup.append(item)
    document.body.append(popup)
    popup.querySelector('button').addEventListener('click', () => { popup.hidden = true })

    click(quote)
    click(popup.querySelector('span'))

    expect(popup.hidden).toBe(true)
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)
    expect(painted()).toEqual(['beta'])

    click(row('3'))
    expect(activeQuoteSource()).toBeNull()
    expect(painted()).toBeUndefined()
  })

  test('another quote takes over', () => {
    const other = message({ creativeId: 3, anchors: [{ kind: 'creative', text: 'Delta', ranges: [] }] },
      '<div class="comment-content"><blockquote>Delta</blockquote></div>')
    click(quote)
    click(other.querySelector('blockquote'))

    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(false)
    expect(quote.classList.contains(TRIGGER_CLASS)).toBe(false)
    expect(row('3').classList.contains(SOURCE_CLASS)).toBe(true)
    expect(painted()).toEqual(['Delta'])
  })

  test('Escape and a page swap clear it', () => {
    click(quote)
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }))
    expect(activeQuoteSource()).not.toBeNull()
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    expect(activeQuoteSource()).toBeNull()

    click(quote)
    const detail = { render: jest.fn() }
    document.dispatchEvent(new CustomEvent('turbo:before-render', { detail }))
    expect(activeQuoteSource()).not.toBeNull()
    detail.render()
    expect(activeQuoteSource()).toBeNull()
  })

  test('selecting text inside the quote does not activate it', () => {
    const range = document.createRange()
    range.selectNodeContents(quote)
    window.getSelection().addRange(range)
    click(quote)
    expect(activeQuoteSource()).toBeNull()
  })

  test('clicks with nothing active, or on text nodes, are harmless', () => {
    click(row('3'))
    expect(activeQuoteSource()).toBeNull()
    const event = new MouseEvent('click', { bubbles: true })
    Object.defineProperty(event, 'target', { value: quote.firstChild })
    document.dispatchEvent(event)
    expect(activeQuoteSource().trigger).toBe(quote)
    const orphan = new MouseEvent('click')
    Object.defineProperty(orphan, 'target', { value: document.createTextNode('x') })
    document.dispatchEvent(orphan)
    expect(activeQuoteSource()).not.toBeNull()
  })

  test('opens every collapsed ancestor before scrolling to a loaded source', () => {
    const outer = document.createElement('div')
    outer.innerHTML = `
      <div id="creative-children-1" class="creative-children" data-expanded="false" style="display:none">
      <creative-tree-row creative-id="10" parent-id="1"></creative-tree-row>
      <div id="creative-children-10" class="creative-children" data-expanded="false" style="display:none"></div>
      </div>`
    row('1').after(outer.firstElementChild)
    const source = row('2')
    const inner = document.getElementById('creative-children-10')
    inner.append(source)
    source.scrollIntoView = jest.fn(() => {
      expect(inner.style.display).toBe('')
      expect(document.getElementById('creative-children-1').style.display).toBe('')
    })

    click(quote)

    expect(source.scrollIntoView).toHaveBeenCalledTimes(1)
    expect(row('1').expanded).toBe(true)
    expect(row('10').expanded).toBe(true)
    expect(source.classList.contains(SOURCE_CLASS)).toBe(true)
    expect(painted()).toEqual(['beta'])
  })

  test('repaints on the attached comment after a Turbo-style replacement', async () => {
    const item = message({ commentId: 50 }, '<div class="comment-content"><blockquote>hello</blockquote></div>')
    const trigger = item.querySelector('blockquote')
    const original = document.querySelector('[data-comment-id="50"]')
    const replacement = original.cloneNode(true)
    replacement.querySelector('.comment-content').textContent = 'New hello there'

    click(trigger)
    original.replaceWith(replacement)
    await Promise.resolve()

    expect(original.classList.contains(SOURCE_CLASS)).toBe(false)
    expect(replacement.classList.contains(SOURCE_CLASS)).toBe(true)
    expect(trigger.classList.contains(TRIGGER_CLASS)).toBe(true)
    const [range] = highlights.get(HIGHLIGHT_NAME).ranges
    expect(replacement.contains(range.startContainer)).toBe(true)
    expect(range.toString()).toBe('hello')
  })

  test('repaints when the source re-renders', () => {
    click(quote)
    row('2').querySelector('.creative-content').innerHTML = 'New beta text'
    return Promise.resolve().then(() => {
      expect(painted()).toEqual(['beta'])
      expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)
    })
  })

  test('a re-render that moves the text moves the selection', async () => {
    const moving = message({ creativeId: 1, anchors: [{ kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10, text: 'beta' }] }] },
      '<div class="comment-content"><blockquote>beta</blockquote></div>')
    click(moving.querySelector('blockquote'))
    row('2').querySelector('.creative-content').textContent = 'Alpha gamma'
    row('3').querySelector('.creative-content').textContent = 'Delta beta'
    await Promise.resolve()
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(false)
    expect(row('3').classList.contains(SOURCE_CLASS)).toBe(true)
    expect(painted()).toEqual(['beta'])
  })

  test('without the Highlight API the block is still selected', () => {
    delete window.Highlight
    click(quote)
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
  })

  test('a quote with nothing to look up does nothing', () => {
    const bare = message({ creativeId: 2 }, '<a class="comment-creative-quote-source" href="/creatives/2">src</a>')
    const link = bare.querySelector('a')
    const event = new MouseEvent('click', { bubbles: true, cancelable: true })
    link.dispatchEvent(event)
    expect(activeQuoteSource()).toBeNull()
  })
})

describe('the source link', () => {
  test('selects in place when the source is on the page', () => {
    const item = message({ creativeId: 2, anchors: [{ kind: 'creative', text: 'gamma', ranges: [] }], url: '/creatives/2' },
      '<a class="comment-creative-quote-source" href="/creatives/2">src</a>')
    const link = item.querySelector('a')
    const first = new MouseEvent('click', { bubbles: true, cancelable: true })
    link.dispatchEvent(first)
    expect(first.defaultPrevented).toBe(true)
    expect(painted()).toEqual(['gamma'])

    const second = new MouseEvent('click', { bubbles: true, cancelable: true })
    link.dispatchEvent(second)
    expect(second.defaultPrevented).toBe(true)
    expect(activeQuoteSource()).toBeNull()
  })

  test.each([{ metaKey: true }, { ctrlKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }])(
    'leaves native navigation and the active quote alone for %j', (options) => {
    const item = message({ creativeId: 2, anchors: [{ kind: 'creative', text: 'gamma', ranges: [] }], url: '/creatives/2' },
      '<a class="comment-creative-quote-source" href="/creatives/2" data-turbo-frame="_top">src</a>')
    const link = item.querySelector('a')
    const cancellations = []
    link.addEventListener('click', event => {
      cancellations.push(event.defaultPrevented)
      event.preventDefault()
    })
    const modifiedClick = () => link.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ...options }))

    modifiedClick()
    expect(activeQuoteSource()).toBeNull()
    expect(window.sessionStorage.getItem(PENDING_KEY)).toBeNull()

    click(link)
    expect(painted()).toEqual(['gamma'])

    modifiedClick()
    expect(painted()).toEqual(['gamma'])
    expect(cancellations).toEqual([false, true, false])
  })

  test.each([false, true])('waits for every creative source after navigation (mixed quotes: %s)', async (mixed) => {
    const creativeAnchors = [
      { kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10 }] },
      { kind: 'creative', text: 'Omega', ranges: [{ id: 404, start: 0, end: 5 }] },
    ]
    const commentAnchor = { kind: 'comment', text: 'hello', ranges: [{ id: 50, start: 11, end: 16 }] }
    const anchors = mixed ? [commentAnchor, ...creativeAnchors] : creativeAnchors
    const item = message({ creativeId: 1, anchors, url: '/creatives/1' },
      '<a class="comment-creative-quote-source" href="/creatives/1">src</a>')
    const link = item.querySelector('a')
    let intercepted
    link.addEventListener('click', event => {
      intercepted = event.defaultPrevented
      event.preventDefault()
    })
    click(link)

    expect(intercepted).toBe(false)
    expect(activeQuoteSource()).toBeNull()
    expect(JSON.parse(window.sessionStorage.getItem(PENDING_KEY)).quotes)
      .toEqual(creativeAnchors.map(anchor => ({ ...anchor, scopeId: 1 })))
    document.querySelector('[data-comment-id="50"]').remove()
    expect(applyPendingQuoteSource()).toBe(false)
    expect(activeQuoteSource()).toBeNull()

    document.body.insertAdjacentHTML('beforeend',
      '<creative-tree-row creative-id="404" parent-id="1"><div class="creative-content">Omega</div></creative-tree-row>')
    await Promise.resolve()
    expect(painted()).toEqual(['beta', 'Omega'])
  })

  test('navigates normally and highlights after the page loads', () => {
    const item = message({ creativeId: 404, anchors: [{ kind: 'creative', text: 'gamma', ranges: [] }], url: '/creatives/404' },
      '<a class="comment-creative-quote-source" href="/creatives/404">src</a>')
    const event = new MouseEvent('click', { bubbles: true, cancelable: true })
    item.querySelector('a').addEventListener('click', e => e.preventDefault())
    item.querySelector('a').dispatchEvent(event)

    expect(JSON.parse(window.sessionStorage.getItem(PENDING_KEY)).quotes)
      .toEqual([{ kind: 'creative', text: 'gamma', ranges: [], scopeId: 404 }])
  })
})

describe('a quote whose source is not on the page', () => {
  const offPage = { kind: 'creative', text: 'Omega', ranges: [{ id: 404, start: 0, end: 5, text: 'Omega' }] }

  test('opens the quoted creative with Turbo', () => {
    window.Turbo = { visit: jest.fn() }
    const item = message({ creativeId: 404, anchors: [offPage], url: '/creatives/404' },
      '<div class="comment-content"><blockquote>Omega</blockquote></div>')
    click(item.querySelector('blockquote'))

    expect(window.Turbo.visit).toHaveBeenCalledWith('/creatives/404')
    expect(window.sessionStorage.getItem(PENDING_KEY)).toContain('Omega')
  })

  test.each([false, true])('opens the source when an anchored row is missing (other row visible: %s)', async (visible) => {
    window.Turbo = { visit: jest.fn() }
    if (!visible) row('2').remove()
    const anchor = { kind: 'creative', text: 'beta Omega', ranges: [
      { id: 2, start: 6, end: 10, text: 'beta' },
      ...offPage.ranges,
    ] }
    const item = message({ creativeId: 1, anchors: [anchor], url: '/creatives/1' },
      '<div class="comment-content"><blockquote>beta Omega</blockquote></div>')
    click(item.querySelector('blockquote'))

    expect(window.Turbo.visit).toHaveBeenCalledWith('/creatives/1')
    expect(activeQuoteSource()).toBeNull()
    expect(window.sessionStorage.getItem(PENDING_KEY)).toContain('Omega')

    expect(applyPendingQuoteSource()).toBe(false)
    if (!visible) {
      document.body.insertAdjacentHTML('beforeend',
        '<creative-tree-row creative-id="2" parent-id="1"><div class="creative-content">Alpha beta</div></creative-tree-row>')
    }
    document.body.insertAdjacentHTML('beforeend',
      '<creative-tree-row creative-id="404" parent-id="1"><div class="creative-content">Omega</div></creative-tree-row>')
    await Promise.resolve()
    expect(painted()).toEqual(['beta', 'Omega'])
  })

  test('falls back to a full navigation without Turbo', () => {
    uninstall()
    const assign = jest.fn()
    const win = {
      Element: window.Element,
      getSelection: () => window.getSelection(),
      sessionStorage: window.sessionStorage,
      location: { assign },
    }
    uninstall = installQuoteSourceHighlight(document, win)
    const item = message({ creativeId: 404, anchors: [offPage], url: '/creatives/404' },
      '<div class="comment-content"><blockquote>Omega</blockquote></div>')
    click(item.querySelector('blockquote'))
    expect(assign).toHaveBeenCalledWith('/creatives/404')
  })

  test('a missing chat message or a missing url stays put', () => {
    window.Turbo = { visit: jest.fn() }
    const comment = message({ commentId: 404, anchors: [{ kind: 'comment', text: 'gone', ranges: [] }] },
      '<div class="comment-content"><blockquote>gone</blockquote></div>')
    click(comment.querySelector('blockquote'))
    const noUrl = message({ creativeId: 404, anchors: [offPage] }, '<div class="comment-content"><blockquote>Omega</blockquote></div>')
    click(noUrl.querySelector('blockquote'))

    expect(window.Turbo.visit).not.toHaveBeenCalled()
    expect(window.sessionStorage.getItem(PENDING_KEY)).toBeNull()
  })

  test('Escape cancels a pending chat destination lookup', async () => {
    window.Turbo = { visit: jest.fn() }
    let respond
    window.fetch = jest.fn(() => new Promise(resolve => { respond = resolve }))
    try {
      const item = message({ commentId: 404, chatDestinationUrl: '/quotes/70' },
        '<div class="comment-content"><blockquote>Elsewhere</blockquote></div>')
      click(item.querySelector('blockquote'))
      const [url, { signal }] = window.fetch.mock.calls[0]
      expect(url.searchParams.get('source_id')).toBe('404')
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
      expect(signal.aborted).toBe(true)
      respond({ status: 200, json: async () => ({ url: '/creatives?id=9&comment_id=404' }) })
      await new Promise(resolve => setTimeout(resolve, 0))
      expect(window.Turbo.visit).not.toHaveBeenCalled()
      expect(window.sessionStorage.getItem(PENDING_KEY)).toBeNull()
    } finally {
      delete window.fetch
    }
  })

  test('survives storage that refuses writes', () => {
    window.Turbo = { visit: jest.fn() }
    jest.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('denied') })
    const item = message({ creativeId: 404, anchors: [offPage], url: '/creatives/404' },
      '<div class="comment-content"><blockquote>Omega</blockquote></div>')
    expect(() => click(item.querySelector('blockquote'))).not.toThrow()
    expect(window.Turbo.visit).toHaveBeenCalled()
  })
})

describe('chat sources in older history', () => {
  function setup() {
    const item = message({ commentId: 12 }, '<div class="comment-content" data-rendered="true"><blockquote>old words</blockquote></div>')
    const trigger = item.querySelector('blockquote')
    const list = document.createElement('div')
    list.append(item)
    document.body.append(list)

    const controller = new ListController({})
    Object.defineProperties(controller, { element: { value: list }, listTarget: { value: list } })
    controller.creativeId = 1
    controller.prevMsgNavigator = { anchorId: null }
    controller.fetchComments = jest.fn()
    controller.recordRenderedAllTopicWatermarks = jest.fn()
    controller.markCommentsRead = jest.fn()
    let finished
    list.addEventListener('quote-source:load-history', event => {
      finished = controller.loadQuoteHistory(event)
    })
    return { controller, trigger, done: () => finished }
  }

  const comment = (id, text) =>
    `<div class="comment-item" data-comment-id="${id}"><div class="comment-content">${text}</div></div>`

  test('loads older pages and highlights the original passage and its quote together', async () => {
    const { controller, trigger, done } = setup()
    controller.fetchComments.mockResolvedValueOnce(comment(30, 'another message'))
      .mockResolvedValueOnce(comment(12, 'some old words here'))

    click(trigger)
    await done()

    expect(controller.fetchComments.mock.calls).toEqual([
      [{ before_id: 70 }, { pagination: true }],
      [{ before_id: 30 }, { pagination: true }],
    ])
    expect(trigger.classList.contains(TRIGGER_CLASS)).toBe(true)
    expect(painted()).toEqual(['old words'])
    expect(document.querySelector('[data-comment-id="12"]').scrollIntoView).toHaveBeenCalled()
  })

  test.each(['Escape', 'topic change'])('does not activate a source after %s', async action => {
    const { controller, trigger, done } = setup()
    let complete
    controller.fetchComments.mockImplementation(() => new Promise(resolve => { complete = resolve }))

    click(trigger)
    if (action === 'Escape') document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    else controller.currentTopicId = '2'
    complete(comment(12, 'old words'))
    await done()

    expect(controller.fetchComments).toHaveBeenCalledTimes(1)
    expect(trigger.classList.contains(TRIGGER_CLASS)).toBe(false)
    expect(painted()).toBeUndefined()
  })

  test.each(['', comment(10, 'different message')])('stops when the source cannot be reached (%s)', async html => {
    const { controller, trigger, done } = setup()
    controller.fetchComments.mockResolvedValue(html)

    click(trigger)
    await done()

    expect(controller.fetchComments).toHaveBeenCalledTimes(1)
    expect(painted()).toBeUndefined()
  })

  test('ends the request when loading history fails', async () => {
    const { controller, trigger, done } = setup()
    const error = new Error('offline')
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {})
    controller.fetchComments.mockRejectedValue(error)

    click(trigger)
    await done()

    expect(warn).toHaveBeenCalledWith('Failed to load quoted chat history', error)
    expect(painted()).toBeUndefined()
  })
})

describe('applyPendingQuoteSource', () => {
  const pending = (quotes, at = Date.now()) => window.sessionStorage.setItem(PENDING_KEY, JSON.stringify({ quotes, at }))
  const gamma = [{ kind: 'creative', text: 'gamma', ranges: [], scopeId: 2 }]

  test('highlights right away when the rows are there, once', () => {
    pending(gamma)
    document.dispatchEvent(new Event('turbo:load'))
    expect(painted()).toEqual(['gamma'])
    expect(window.sessionStorage.getItem(PENDING_KEY)).toBeNull()
    expect(applyPendingQuoteSource()).toBe(false)
  })

  test('waits for the rows to render', async () => {
    pending([{ kind: 'creative', text: 'Late text', ranges: [], scopeId: 77 }])
    expect(applyPendingQuoteSource()).toBe(false)

    document.body.insertAdjacentHTML('beforeend', '<div>unrelated</div>')
    await Promise.resolve()
    expect(activeQuoteSource()).toBeNull()
    document.body.insertAdjacentHTML('beforeend',
      '<creative-tree-row creative-id="77"><div class="creative-content">Late text</div></creative-tree-row>')
    await Promise.resolve()
    expect(painted()).toEqual(['Late text'])
  })

  test.each([
    ['Escape', () => document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' })), undefined],
    ['another block', () => click(row('3')), undefined],
    ['another quote', () => {
      const html = '<div class="comment-content"><blockquote>gamma</blockquote></div>'
      const item = message({ creativeId: 2, anchors: gamma }, html)
      click(item.querySelector('blockquote'))
    }, ['gamma']],
  ])('cancels a pending quote on %s before its source renders', async (_action, dismiss, expected) => {
    pending([{ kind: 'creative', text: 'Late text', ranges: [], scopeId: 77 }])
    applyPendingQuoteSource()
    dismiss()
    document.body.insertAdjacentHTML('beforeend',
      '<creative-tree-row creative-id="77"><div class="creative-content">Late text</div></creative-tree-row>')
    await Promise.resolve()

    expect(painted()).toEqual(expected)
    expect(row('77').classList.contains(SOURCE_CLASS)).toBe(false)
  })

  test('gives up after a while', () => {
    jest.useFakeTimers()
    try {
      pending([{ kind: 'creative', text: 'Never', ranges: [], scopeId: 88 }])
      applyPendingQuoteSource()
      jest.advanceTimersByTime(8000)
      document.body.insertAdjacentHTML('beforeend',
        '<creative-tree-row creative-id="88"><div class="creative-content">Never</div></creative-tree-row>')
      return Promise.resolve().then(() => expect(activeQuoteSource()).toBeNull())
    } finally {
      jest.useRealTimers()
    }
  })

  test('ignores stale, unreadable or empty requests', () => {
    pending(gamma, Date.now() - 60000)
    expect(applyPendingQuoteSource()).toBe(false)
    window.sessionStorage.setItem(PENDING_KEY, '{bad')
    expect(applyPendingQuoteSource()).toBe(false)
    pending([])
    expect(applyPendingQuoteSource()).toBe(false)
    expect(activeQuoteSource()).toBeNull()
  })

  test('without MutationObserver it only tries once', () => {
    pending([{ kind: 'creative', text: 'Later', ranges: [], scopeId: 99 }])
    const win = { sessionStorage: window.sessionStorage, CSS: window.CSS }
    expect(applyPendingQuoteSource(document, win)).toBe(false)
  })
})

describe('activateQuoteSource', () => {
  test('does not activate an empty list', () => {
    expect(activateQuoteSource([])).toBe(false)
  })

  test('returns false when no source is on the page', () => {
    expect(activateQuoteSource([{ kind: 'creative', text: 'x', ranges: [], scopeId: 404 }])).toBe(false)
  })

  test('can skip scrolling and works without MutationObserver', () => {
    const win = { CSS: window.CSS, Highlight: FakeHighlight }
    expect(activateQuoteSource([{ kind: 'creative', text: 'gamma', ranges: [], scopeId: 2 }], { win, scroll: false })).toBe(true)
    expect(row('2').scrollIntoView).not.toHaveBeenCalled()
    expect(activeQuoteSource().observer).toBeNull()
    clearQuoteSource()
    clearQuoteSource()
  })

  test('a repaint after clearing is ignored', () => {
    const frames = []
    window.requestAnimationFrame.mockImplementation((cb) => { frames.push(cb); return 1 })
    activateQuoteSource([{ kind: 'creative', text: 'gamma', ranges: [], scopeId: 2 }], { scroll: false })
    row('2').querySelector('.creative-content').append(' more')
    return Promise.resolve().then(() => {
      // A second change before the frame runs is folded into it.
      row('2').querySelector('.creative-content').append(' again')
      return Promise.resolve()
    }).then(() => {
      expect(frames).toHaveLength(1)
      clearQuoteSource()
      frames[0]()
      expect(activeQuoteSource()).toBeNull()
    })
  })

  test('a quote without ranges is looked up by its text', () => {
    expect(activateQuoteSource([{ kind: 'creative', text: 'gamma', scopeId: 2 }])).toBe(true)
    expect(painted()).toEqual(['gamma'])
  })
})

test('installing twice returns the same uninstaller', () => {
  expect(installQuoteSourceHighlight()).toBe(uninstall)
})

describe('a creative navigator registered by the page hosting the chat', () => {
  const anchor = { kind: 'creative', text: 'beta', ranges: [{ id: 2, start: 6, end: 10, text: 'beta' }] }
  let navigator
  let unregister
  let quote

  beforeEach(() => {
    navigator = { reveal: jest.fn(() => true), clear: jest.fn() }
    unregister = registerCreativeNavigator(navigator)
    const item = message({ creativeId: 2, anchors: [anchor], url: '/creatives/2' },
      '<div class="comment-content"><blockquote>beta</blockquote></div>')
    quote = item.querySelector('blockquote')
  })

  afterEach(() => unregister())

  test('shows the source instead of the page\'s rows, and clears it on a second click', () => {
    click(quote)

    expect(navigator.reveal).toHaveBeenCalledWith([{ ...anchor, scopeId: 2 }], { payload: expect.objectContaining({ url: '/creatives/2' }), trigger: quote })
    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(false)
    expect(quote.classList.contains(TRIGGER_CLASS)).toBe(true)
    expect(navigator.clear).not.toHaveBeenCalled()

    click(quote)
    expect(navigator.clear).toHaveBeenCalledTimes(1)
    expect(quote.classList.contains(TRIGGER_CLASS)).toBe(false)
  })

  test('clears the previous reveal before showing the next one', () => {
    const other = message({ creativeId: 3, anchors: [], url: '/creatives/3' },
      '<div class="comment-content"><blockquote>Delta</blockquote></div>').querySelector('blockquote')
    const calls = []
    navigator.reveal.mockImplementation(() => { calls.push('reveal'); return true })
    navigator.clear.mockImplementation(() => calls.push('clear'))

    click(quote)
    click(other)
    expect(calls).toEqual(['reveal', 'clear', 'reveal'])
    expect(quote.classList.contains(TRIGGER_CLASS)).toBe(false)
    expect(other.classList.contains(TRIGGER_CLASS)).toBe(true)
  })

  test('keeps a source link from opening the creative', () => {
    const link = message({ creativeId: 2, anchors: [anchor], url: '/creatives/2' },
      '<a class="comment-creative-quote-source" href="/creatives/2">Doc</a><div class="comment-content"></div>')
      .querySelector('a')
    const event = new MouseEvent('click', { bubbles: true, cancelable: true })
    link.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(true)
  })

  test('falls back to the page\'s rows when the navigator does not handle the quote', () => {
    navigator.reveal.mockReturnValue(false)
    click(quote)

    expect(row('2').classList.contains(SOURCE_CLASS)).toBe(true)
    expect(painted()).toEqual(['beta'])
  })
})
