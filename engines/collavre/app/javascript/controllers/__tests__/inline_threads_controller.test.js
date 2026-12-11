/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'
import { Application, Controller } from '@hotwired/stimulus'

const csrfFetch = jest.fn()
const alertDialog = jest.fn()
const confirmDialog = jest.fn()

jest.unstable_mockModule('../../lib/api/csrf_fetch', () => ({ default: csrfFetch }))
jest.unstable_mockModule('../../lib/utils/dialog', () => ({ alertDialog, confirmDialog }))
jest.unstable_mockModule('../../lib/utils/markdown', () => ({
  renderCommentMarkdown: text => `<p>${text.replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')}</p>`,
}))

const { default: InlineThreadsController, resetInlineThreadStates } = await import('../inline_threads_controller')
const { hashText, MESSAGE_KEY } = await import('../../lib/inline_thread_blocks')
const { highlightComment } = await import('../comments/comment_highlight')

const I18N = {
  ask: 'Ask', review: 'Review', ask_hint: 'ask hint', review_hint: 'review hint',
  ask_placeholder: 'Ask…', review_placeholder: 'Change…', send: 'Send', close: 'Close',
  thread_label: 'Thread (%{count})', open_thread: 'Open thread (%{count})', applied_mark: 'Applied',
  detached_title: 'Detached threads', detached_hint: 'gone', send_failed: 'send failed',
  action_failed: 'action failed', applied: 'applied!', rejected: 'rejected!', stale_confirm: 'stale?',
  ask_message_placeholder: 'Follow up…', review_message_placeholder: 'Change the document…',
  selection_label: 'Selected passage', remove_selection: 'Remove passage', start_thread: 'Thread',
}

const BODY = '<p>Intro</p><ul><li>one<ul><li>nested</li></ul></li><li>two</li></ul>' +
  '<table><tbody><tr><td>a</td><td>b</td></tr></tbody></table>'

const key = (path, text) => `${path}:${hashText(text)}`
const TWO = key('ul1/li2', 'two')
const ROW = key('table1/tr1', 'ab')

function threadComment(id, anchor, { content = 'hi **x**', userId = 1, ai = false, proposal = null, root = null } = {}) {
  const body = proposal
    ? `<div class="inline-proposal" data-proposal-state="${proposal}">
         <button class="inline-proposal-reject" data-action="inline-threads#rejectProposal" data-url="/p/${id}/reject"></button>
         <button class="inline-proposal-apply" data-action="inline-threads#applyProposal" data-url="/p/${id}/apply"
                 data-stale="${proposal === 'stale'}"></button>
       </div>`
    : `<div class="inline-thread-content">${content}</div>`
  return `<div class="inline-thread-comment" id="comment_${id}" data-inline-threads-target="comment"
               data-action="inline-thread:reveal->inline-threads#revealLinked"
               data-inline-anchor="${anchor}" ${root ? `data-inline-root="${root}"` : ''} data-comment-id="${id}" data-user-id="${userId}" data-ai-user="${ai}">
            <div class="inline-thread-comment-head">
              <button type="button" class="inline-thread-delete" hidden data-action="inline-threads#deleteComment"
                      data-url="/comments/${id}" data-confirm-message="sure?"></button>
            </div>${body}</div>`
}

function messageHtml({ body = BODY, comments = '', ai = true, rendered = true, contentClass = '', host = false, userId = 7 } = {}) {
  return `<div class="comment-item" id="comment_2" data-controller="inline-threads" data-comment-id="2" data-ai-user="${ai}"
               data-thread-host="${host}" data-user-id="${userId}">
      <div class="comment-content ${contentClass}"${rendered ? ' data-rendered="true"' : ''}>${body}</div>
      <div class="inline-thread-store" id="inline_threads_2" hidden data-inline-threads-target="store"
           data-comments-url="/creatives/1/comments" data-i18n='${JSON.stringify(I18N)}'>${comments}</div>
    </div>`
}

const settle = () => new Promise(resolve => setTimeout(resolve, 40))
const response = (ok, { status = ok ? 200 : 422, text = '', json } = {}) => ({
  ok, status, text: async () => text, json: json ? async () => json : async () => { throw new Error('not json') },
})

describe('InlineThreadsController', () => {
  let application
  const toasts = []

  const message = () => document.getElementById('comment_2')
  const content = () => message().querySelector('.comment-content')
  const store = () => document.getElementById('inline_threads_2')
  const blockOf = anchor => (content().dataset.blockKey === anchor ? content() : content().querySelector(`[data-block-key="${anchor}"]`))
  const panel = () => message().querySelector('.inline-thread-panel')
  const input = () => panel().querySelector('.inline-thread-input')
  const controller = () => application.getControllerForElementAndIdentifier(message(), 'inline-threads')

  async function mount(options = {}, { noticeBar = true } = {}) {
    document.body.dataset.currentUserId = '1'
    document.body.innerHTML = (noticeBar ? '<div data-controller="notice-bar"></div>' : '') + messageHtml(options)
    await settle()
  }

  function hover(element) {
    element.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }))
    return message().querySelector('.inline-thread-toolbar')
  }

  async function open(anchor, mode = 'ask') {
    hover(blockOf(anchor)).querySelector(`[data-mode="${mode}"]`).click()
    await settle()
    return panel()
  }

  async function send(text, init = {}) {
    input().value = text
    input().dispatchEvent(new Event('input', { bubbles: true }))
    input().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true, ...init }))
    await settle()
  }

  beforeEach(() => {
    application = Application.start()
    application.register('inline-threads', InlineThreadsController)
    application.register('notice-bar', class extends Controller {
      toasts = { show: message => toasts.push(message) }
    })
  })

  afterEach(() => {
    application.stop()
    document.body.innerHTML = ''
    resetInlineThreadStates()
    toasts.length = 0
    jest.clearAllMocks()
  })

  describe('decoration', () => {
    test('keys the blocks, badges those with a thread and renders thread comments', async () => {
      await mount({
        comments: threadComment(10, TWO) + threadComment(11, TWO, { userId: 9, ai: true, content: '...' }) +
          threadComment(12, ROW, { proposal: 'applied' }),
      })

      expect(Array.from(content().querySelectorAll('[data-block-key]')).map(e => e.dataset.blockKey)).toEqual([
        key('p1', 'Intro'), key('ul1/li1', 'one'), key('ul1/li1/ul1/li1', 'nested'), TWO, ROW,
      ])
      const badge = blockOf(TWO).querySelector('.inline-thread-badge')
      expect(badge.textContent).toBe('💬 2')
      expect(badge.getAttribute('aria-label')).toBe('Open thread (2)')
      // A table row keeps its UI in its last cell; an applied revision marks the badge.
      const rowBadge = blockOf(ROW).lastElementChild.querySelector('.inline-thread-badge')
      expect(rowBadge.textContent).toBe('💬 1 · ✓ Applied')
      expect(rowBadge.classList).toContain('inline-thread-badge--applied')
      expect(blockOf(key('p1', 'Intro')).querySelector('.inline-thread-badge')).toBeNull()

      expect(document.querySelector('#comment_10 .inline-thread-content').innerHTML).toBe('<p>hi <strong>x</strong></p>')
      expect(document.querySelector('#comment_11 .inline-thread-content').innerHTML).toContain('streaming-dots')
      expect(document.querySelector('#comment_10 .inline-thread-delete').hidden).toBe(false)
      expect(document.querySelector('#comment_11 .inline-thread-delete').hidden).toBe(true)
      expect(message().querySelector('.inline-thread-detached')).toBeNull()
      expect(store().children).toHaveLength(3)
    })

    test('waits for the message to be rendered and to finish streaming', async () => {
      await mount({ rendered: false, comments: threadComment(10, TWO) })
      expect(content().querySelector('[data-block-key]')).toBeNull()
      hover(content().querySelector('p'))
      expect(message().querySelector('.inline-thread-toolbar')).toBeNull()

      content().classList.add('streaming')
      content().dataset.rendered = 'true'
      content().append(document.createElement('p'))
      await settle()
      expect(content().querySelector('[data-block-key]')).toBeNull()

      content().classList.remove('streaming')
      content().lastElementChild.remove()
      await settle()
      expect(blockOf(TWO).querySelector('.inline-thread-badge').textContent).toBe('💬 1')
    })

    test('does nothing for a message without content or store, and stops cleanly mid-frame', async () => {
      document.body.innerHTML = '<div id="comment_2" data-controller="inline-threads" data-comment-id="2"></div>'
      await settle()
      expect(controller().content).toBeUndefined()
      message().remove()
      await settle()

      document.body.innerHTML = messageHtml()
      await new Promise(resolve => setTimeout(resolve, 0))
      message().remove() // disconnects with the first decoration still scheduled
      await settle()
      expect(document.querySelector('.inline-thread-badge')).toBeNull()
    })

    test('shows threads whose block is gone as detached', async () => {
      await mount({ comments: threadComment(10, 'ol9/li9:00000000') + threadComment(11, TWO) })

      const detached = message().querySelector('.inline-thread-detached')
      expect(detached.nextElementSibling).toBe(content())
      expect(detached.querySelector('.inline-thread-detached-title').textContent).toBe('Detached threads')
      expect(detached.querySelector('.inline-thread-panel-body').children).toHaveLength(1)
      expect(detached.querySelector('#comment_10')).not.toBeNull()
    })
  })

  describe('toolbar', () => {
    test('follows the hovered block and offers review only on an agent message', async () => {
      await mount()
      const toolbar = hover(blockOf(TWO))
      expect(Array.from(toolbar.querySelectorAll('[data-mode]')).map(b => b.dataset.mode)).toEqual(['ask', 'review'])
      expect(toolbar.parentElement).toBe(blockOf(TWO))
      expect(hover(blockOf(TWO))).toBe(toolbar) // same block: nothing to do
      expect(hover(toolbar)).toBe(toolbar) // over our own UI

      // In a list item with nested items the toolbar sits with the item's own text.
      const parent = blockOf(key('ul1/li1', 'one'))
      hover(parent)
      expect(toolbar.nextElementSibling).toBe(parent.querySelector('ul'))
      hover(blockOf(ROW).firstElementChild)
      expect(toolbar.parentElement).toBe(blockOf(ROW).lastElementChild)

      toolbar.click() // between the buttons
      expect(panel()).toBeNull()
      content().dispatchEvent(new MouseEvent('mouseleave'))
      expect(message().querySelector('.inline-thread-toolbar')).toBeNull()

      await mount({ ai: false })
      expect(Array.from(hover(blockOf(TWO)).querySelectorAll('[data-mode]')).map(b => b.dataset.mode)).toEqual(['ask'])
    })

    test('a tap shows the toolbar where there is no hover', async () => {
      await mount()
      blockOf(TWO).dispatchEvent(new MouseEvent('click', { bubbles: true }))
      expect(message().querySelector('.inline-thread-toolbar').parentElement).toBe(blockOf(TWO))
      content().dispatchEvent(new MouseEvent('click', { bubbles: true })) // not on a block
      expect(message().querySelector('.inline-thread-toolbar').parentElement).toBe(blockOf(TWO))
    })
  })

  describe('panel', () => {
    test('opens under its block with the thread, switches mode and closes back to a badge', async () => {
      await mount({ comments: threadComment(10, TWO) + threadComment(11, ROW) })
      const opened = await open(TWO, 'review')

      expect(opened.parentElement).toBe(blockOf(TWO))
      expect(opened.dataset.mode).toBe('review')
      expect(input().placeholder).toBe('Change…')
      expect(document.activeElement).toBe(input())
      expect(opened.querySelector('.inline-thread-panel-title').textContent).toBe('Thread (1)')
      expect(opened.querySelector('.inline-thread-panel-body #comment_10')).not.toBeNull()
      expect(store().querySelector('#comment_11')).not.toBeNull()

      opened.querySelector('.inline-thread-modes [data-mode="ask"]').click()
      expect(opened.dataset.mode).toBe('ask')
      expect(opened.querySelector('[data-mode="ask"]').getAttribute('aria-pressed')).toBe('true')
      opened.querySelector('.inline-thread-modes').click()
      expect(opened.dataset.mode).toBe('ask')

      // Clicks inside the thread never reach the chat's own handlers.
      const outside = jest.fn()
      message().addEventListener('click', outside)
      opened.querySelector('.inline-thread-panel-title').click()
      expect(outside).not.toHaveBeenCalled()

      // Hovering again reuses the open panel.
      await open(TWO, 'review')
      expect(message().querySelectorAll('.inline-thread-panel')).toHaveLength(1)
      expect(panel().dataset.mode).toBe('review')

      opened.querySelector('.inline-thread-close').click()
      expect(panel()).toBeNull()
      expect(store().querySelector('#comment_10')).not.toBeNull()
      expect(blockOf(TWO).querySelector('.inline-thread-badge').textContent).toBe('💬 1')
      controller().closePanel(TWO) // already closed
    })

    test('the badge toggles the thread, remembering the mode; Escape closes it', async () => {
      await mount({ comments: threadComment(10, TWO) })
      await open(TWO, 'review')
      const badge = () => blockOf(TWO).querySelector('.inline-thread-badge')

      badge().click()
      expect(panel()).toBeNull()
      badge().click()
      expect(panel().dataset.mode).toBe('review')
      expect(document.activeElement).toBe(input())

      input().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
      expect(panel()).toBeNull()
    })

    test('sits after the table for a row, at the end of a single-line message, before nested items', async () => {
      await mount()
      expect((await open(ROW)).previousElementSibling).toBe(content().querySelector('table'))
      const parentKey = key('ul1/li1', 'one')
      controller().openPanel(controller().blocks.find(block => block.key === parentKey))
      expect(blockOf(parentKey).querySelector('.inline-thread-panel').nextElementSibling.tagName).toBe('UL')
      const introKey = key('p1', 'Intro')
      controller().openPanel(controller().blocks.find(block => block.key === introKey))
      expect(blockOf(introKey).nextElementSibling.classList).toContain('inline-thread-panel')

      await mount({ body: 'just one <b>line</b>', ai: false })
      const single = key('p1', 'just one line')
      expect(content().dataset.blockKey).toBe(single)
      const opened = await open(single)
      expect(content().lastElementChild).toBe(opened)
      // A human's message takes questions only.
      expect(opened.querySelectorAll('.inline-thread-mode-btn')).toHaveLength(1)
      controller().setMode(opened, 'review')
      expect(opened.dataset.mode).toBe('ask')
    })
  })

  describe('sending', () => {
    test('posts a question to the thread and shows the saved comment', async () => {
      await mount()
      await open(TWO)
      csrfFetch.mockResolvedValue(response(true, { text: threadComment(20, TWO, { content: 'why?' }) }))

      await send('  why?  ')

      const [ url, options ] = csrfFetch.mock.calls[0]
      expect(url).toBe('/creatives/1/comments')
      expect(options.method).toBe('POST')
      expect(Object.fromEntries(options.body)).toEqual({
        'comment[content]': 'why?', 'comment[quoted_comment_id]': '2', 'comment[inline_anchor]': TWO,
        'comment[quoted_text]': 'two', 'comment[review_type]': 'question',
      })
      expect(input().value).toBe('')
      expect(panel().querySelector('.inline-thread-panel-body #comment_20')).not.toBeNull()
      expect(panel().querySelector('.inline-thread-panel-title').textContent).toBe('Thread (1)')
      expect(blockOf(TWO).querySelector('.inline-thread-badge').textContent).toBe('💬 1')
      expect(panel().dataset.sending).toBeUndefined()

      // The broadcast of the same comment arrives as well: still one copy.
      controller().adopt(threadComment(20, TWO))
      controller().adopt('')
      await settle()
      expect(document.querySelectorAll('#comment_20')).toHaveLength(1)
    })

    test('a review request carries no question marker; the form button submits too', async () => {
      await mount()
      await open(TWO, 'review')
      csrfFetch.mockResolvedValue(response(true, { text: '' }))
      input().value = 'make it three'
      panel().querySelector('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
      await settle()

      expect(Object.fromEntries(csrfFetch.mock.calls[0][1].body)['comment[review_type]']).toBeUndefined()
    })

    test('ignores empty input, line breaks, IME composition and a second send while one is in flight', async () => {
      await mount()
      await open(TWO)
      await send('   ')
      await send('line', { shiftKey: true })
      await send('조합', { isComposing: true })
      input().dispatchEvent(new KeyboardEvent('keydown', { key: 'a', bubbles: true }))
      expect(csrfFetch).not.toHaveBeenCalled()

      let finish
      csrfFetch.mockReturnValue(new Promise((resolve) => { finish = resolve }))
      await send('first')
      expect(panel().dataset.sending).toBe('true')
      await send('first')
      expect(csrfFetch).toHaveBeenCalledTimes(1)
      finish(response(true))
      await settle()
      expect(panel().dataset.sending).toBeUndefined()
    })

    test('keeps the draft and says why when sending fails', async () => {
      await mount()
      await open(TWO)
      const status = () => panel().querySelector('.inline-thread-status').textContent

      csrfFetch.mockResolvedValueOnce(response(false, { json: { error: 'nope' } }))
      await send('draft')
      expect(status()).toBe('nope')
      expect(input().value).toBe('draft')

      csrfFetch.mockResolvedValueOnce(response(false, { json: { errors: [ 'a', 'b' ] } }))
      await send('draft')
      expect(status()).toBe('a, b')

      csrfFetch.mockResolvedValueOnce(response(false, { json: {} }))
      await send('draft')
      expect(status()).toBe('send failed')

      csrfFetch.mockResolvedValueOnce(response(false))
      await send('draft')
      expect(status()).toBe('send failed')

      csrfFetch.mockRejectedValueOnce(new Error('offline'))
      await send('draft')
      expect(status()).toBe('send failed')
    })
  })

  describe('live updates', () => {
    test('files a broadcast comment into its open thread or its badge', async () => {
      await mount({ comments: threadComment(10, TWO) })
      await open(TWO)

      store().insertAdjacentHTML('beforeend', threadComment(11, TWO, { userId: 9 }) + threadComment(12, ROW, { userId: 9 }))
      await settle()

      expect(panel().querySelectorAll('.inline-thread-comment')).toHaveLength(2)
      expect(panel().querySelector('.inline-thread-panel-title').textContent).toBe('Thread (2)')
      expect(store().querySelector('#comment_12')).not.toBeNull()
      expect(blockOf(ROW).querySelector('.inline-thread-badge').textContent).toBe('💬 1')

      // A deletion elsewhere removes it from the count.
      document.getElementById('comment_11').remove()
      await settle()
      expect(panel().querySelector('.inline-thread-panel-title').textContent).toBe('Thread (1)')
    })

    test('a streamed update replaces the comment instead of nesting in it', async () => {
      await mount({ comments: threadComment(10, TWO, { ai: true, content: '...' }) })
      await open(TWO)

      // Turbo "update" puts the fresh render inside the element with that id.
      document.getElementById('comment_10').innerHTML = threadComment(10, TWO, { ai: true, content: 'done' })
      await settle()

      expect(document.querySelectorAll('#comment_10')).toHaveLength(1)
      expect(panel().querySelector('#comment_10 .inline-thread-content').innerHTML).toBe('<p>done</p>')

      // A second copy of a comment (client insert racing its broadcast) wins over the first.
      store().insertAdjacentHTML('beforeend', threadComment(10, TWO, { content: 'again' }))
      await settle()
      expect(document.querySelectorAll('#comment_10')).toHaveLength(1)
    })

    test('re-anchors threads, the open panel and its draft when the message changes', async () => {
      await mount({ comments: threadComment(10, TWO) + threadComment(11, ROW) })
      await open(TWO, 'review')
      input().value = 'half typed'
      input().dispatchEvent(new Event('input', { bubbles: true }))

      // "two" is edited in place (same path), the table is removed.
      content().innerHTML = '<p>Intro</p><ul><li>one</li><li>two, revised</li></ul>'
      await settle()

      const moved = key('ul1/li2', 'two, revised')
      expect(panel().dataset.blockKey).toBe(moved)
      expect(panel().parentElement).toBe(blockOf(moved))
      expect(panel().dataset.mode).toBe('review')
      expect(input().value).toBe('half typed')
      expect(panel().querySelector('#comment_10')).not.toBeNull()
      expect(message().querySelector('.inline-thread-detached #comment_11')).not.toBeNull()

      // The block of the open panel disappears: the panel goes, the thread is detached.
      content().innerHTML = '<p>Intro</p>'
      await settle()
      expect(panel()).toBeNull()
      expect(message().querySelectorAll('.inline-thread-detached .inline-thread-comment')).toHaveLength(2)
    })

    test('a follow-up on a re-anchored block continues the thread, which then follows its newest anchor', async () => {
      await mount({ comments: threadComment(11, TWO, { root: 10 }) + threadComment(10, TWO, { root: 10 }) })
      content().innerHTML = '<ul><li>one</li><li>two, revised</li></ul>'
      await settle()

      const moved = key('ul1/li2', 'two, revised')
      await open(moved)
      expect(Array.from(panel().querySelectorAll('.inline-thread-comment'), comment => comment.id)).toEqual(['comment_10', 'comment_11'])
      csrfFetch.mockResolvedValue(response(true, { text: threadComment(20, moved, { root: 10, content: 'and now?' }) }))
      await send('and now?')

      expect(Object.fromEntries(csrfFetch.mock.calls[0][1].body)).toMatchObject({
        'comment[inline_anchor]': moved, 'comment[inline_root_id]': '10',
      })

      // The block moves down. Its first anchor would now point at "one" (same
      // path); the follow-up's anchor still finds it by its text.
      content().innerHTML = '<ul><li>zero</li><li>one</li><li>two, revised</li></ul>'
      await settle()

      const again = key('ul1/li3', 'two, revised')
      expect(panel().parentElement).toBe(blockOf(again))
      expect(panel().querySelectorAll('.inline-thread-comment')).toHaveLength(3)
      expect(message().querySelectorAll('.inline-thread-badge')).toHaveLength(1)
    })

    test('an open thread survives the message element being replaced', async () => {
      await mount({ comments: threadComment(10, TWO) })
      await open(TWO)
      input().value = 'keep me'
      input().dispatchEvent(new Event('input', { bubbles: true }))

      message().outerHTML = messageHtml({ comments: threadComment(10, TWO) + threadComment(11, TWO) })
      await settle()

      expect(panel().parentElement).toBe(blockOf(TWO))
      expect(input().value).toBe('keep me')
      expect(panel().querySelectorAll('.inline-thread-comment')).toHaveLength(2)
    })
  })

  describe('proposals', () => {
    const apply = () => panel().querySelector('.inline-proposal-apply')

    test('applies a pending proposal and announces it', async () => {
      await mount({ comments: threadComment(10, TWO, { proposal: 'pending' }) })
      await open(TWO)
      // The server answers with the message rendered anew.
      const fresh = messageHtml({
        body: '<p>Intro</p><ul><li>one</li><li>three</li></ul>', comments: threadComment(10, TWO, { proposal: 'applied' }),
      })
      csrfFetch.mockResolvedValue(response(true, { text: fresh }))

      apply().click()
      await settle()

      const [ url, options ] = csrfFetch.mock.calls[0]
      expect(url).toBe('/p/10/apply')
      expect(options.method).toBe('POST')
      expect(options.body.has('force')).toBe(false)
      expect(confirmDialog).not.toHaveBeenCalled()
      expect(toasts).toEqual([ 'applied!' ])
      // The message is the new version; applying ended the thread, which is
      // folded back into its badge and opens again from it.
      const moved = key('ul1/li2', 'three')
      expect(panel()).toBeNull()
      const badge = blockOf(moved).querySelector('.inline-thread-badge')
      expect(badge.textContent).toBe('💬 1 · ✓ Applied')
      badge.click()
      expect(panel().parentElement).toBe(blockOf(moved))
      expect(panel().querySelector('[data-proposal-state="applied"]')).not.toBeNull()
    })

    test('applies a proposal of a thread whose block is gone', async () => {
      await mount({ comments: threadComment(10, 'ol9/li9:deadbeef', { proposal: 'pending' }) })
      csrfFetch.mockResolvedValue(response(true, { text: '' }))

      message().querySelector('.inline-thread-detached .inline-proposal-apply').click()
      await settle()

      expect(toasts).toEqual([ 'applied!' ])
      expect(message().querySelector('.inline-thread-detached')).not.toBeNull()
    })

    test('keeps the page as it is when the answer is not this message', async () => {
      await mount({ comments: threadComment(10, TWO, { proposal: 'pending' }) })
      await open(TWO)
      const before = message()
      csrfFetch.mockResolvedValue(response(true, { text: '<div id="comment_99"></div>' }))

      apply().click()
      await settle()

      expect(message()).toBe(before)
      expect(toasts).toEqual([ 'applied!' ])
    })

    test('asks before applying over a changed message, whether known up front or found by the server', async () => {
      await mount({ comments: threadComment(10, TWO, { proposal: 'stale' }) })
      await open(TWO)

      confirmDialog.mockResolvedValueOnce(false)
      apply().click()
      await settle()
      expect(confirmDialog).toHaveBeenCalledWith('stale?')
      expect(csrfFetch).not.toHaveBeenCalled()

      confirmDialog.mockResolvedValueOnce(true)
      csrfFetch.mockResolvedValueOnce(response(true))
      apply().click()
      await settle()
      expect(csrfFetch.mock.calls[0][1].body.get('force')).toBe('true')

      // The page still shows it as pending, the server knows better.
      await open(TWO)
      apply().dataset.stale = 'false'
      csrfFetch.mockReset()
      csrfFetch.mockResolvedValueOnce(response(false, { status: 409, json: { error: 'changed meanwhile' } }))
      confirmDialog.mockResolvedValueOnce(false)
      apply().click()
      await settle()
      expect(confirmDialog).toHaveBeenLastCalledWith('changed meanwhile')
      expect(csrfFetch).toHaveBeenCalledTimes(1)

      csrfFetch.mockReset()
      csrfFetch.mockResolvedValueOnce(response(false, { status: 409 })).mockResolvedValueOnce(response(true))
      confirmDialog.mockResolvedValueOnce(true)
      apply().click()
      await settle()
      expect(confirmDialog).toHaveBeenLastCalledWith('stale?')
      expect(csrfFetch.mock.calls[1][1].body.get('force')).toBe('true')
      expect(toasts).toEqual([ 'applied!', 'applied!' ])
    })

    test('rejects a proposal, and reports a failed decision', async () => {
      await mount({ comments: threadComment(10, TWO, { proposal: 'pending' }) }, { noticeBar: false })
      await open(TWO)

      csrfFetch.mockResolvedValueOnce(response(true, { status: 204 }))
      panel().querySelector('.inline-proposal-reject').click()
      await settle()
      expect(csrfFetch.mock.calls[0][0]).toBe('/p/10/reject')
      expect(toasts).toEqual([]) // no notice bar on the page: nothing to announce on
      expect(alertDialog).not.toHaveBeenCalled()

      csrfFetch.mockResolvedValueOnce(response(false, { status: 403, json: { error: 'not yours' } }))
      apply().click()
      await settle()
      expect(alertDialog).toHaveBeenCalledWith('not yours')
    })
  })

  describe('a passage selected in the message', () => {
    const textOf = anchor => blockOf(anchor).firstChild
    const quote = (overrides = {}) => ({
      text: 'tw', ranges: [ { id: 2, start: 14, end: 16, text: 'tw' } ], type: 'question', ...overrides,
      node: 'node' in overrides ? overrides.node : textOf(TWO),
    })
    const chip = () => panel().querySelector('.inline-thread-selection')

    test('opens the thread of its block with the passage attached to the next message', async () => {
      await mount()

      expect(controller().quoteSelection(quote())).toBe(true)

      expect(panel().parentElement).toBe(blockOf(TWO))
      expect(panel().dataset.mode).toBe('ask')
      expect(document.activeElement).toBe(input())
      expect(chip().querySelector('.inline-thread-selection-text').textContent).toBe('tw')
      expect(chip().querySelector('.inline-thread-selection-text').title).toBe('Selected passage')
      expect(chip().nextElementSibling).toBe(panel().querySelector('form'))

      csrfFetch.mockResolvedValue(response(true, { text: '' }))
      await send('why?')

      const sent = Object.fromEntries(csrfFetch.mock.calls[0][1].body)
      expect(JSON.parse(sent['comment[quote_anchors]'])).toEqual([
        { kind: 'comment', text: 'tw', ranges: [ { id: 2, start: 14, end: 16, text: 'tw' } ] },
      ])
      expect(sent['comment[quoted_text]']).toBe('two')
      // Sent once: the next message of the thread is no longer about the passage.
      expect(chip()).toBeNull()
      await send('and?')
      expect(csrfFetch.mock.calls[1][1].body.has('comment[quote_anchors]')).toBe(false)
    })

    test('asks for a revision when picked as a review, from an element as well', async () => {
      await mount()

      expect(controller().quoteSelection(quote({ node: blockOf(TWO), type: 'review' }))).toBe(true)

      expect(panel().dataset.mode).toBe('review')
    })

    test('a newer selection replaces the pending one, and it can be dropped', async () => {
      await mount()
      controller().quoteSelection(quote())
      controller().quoteSelection(quote({ text: 'wo' }))

      expect(message().querySelectorAll('.inline-thread-selection')).toHaveLength(1)
      expect(chip().textContent).toContain('wo')

      chip().querySelector('.inline-thread-selection-remove').click()
      expect(chip()).toBeNull()
      csrfFetch.mockResolvedValue(response(true, { text: '' }))
      await send('plain')
      expect(csrfFetch.mock.calls[0][1].body.has('comment[quote_anchors]')).toBe(false)
    })

    test('stays with its thread when the message is rendered anew', async () => {
      await mount()
      controller().quoteSelection(quote())

      content().innerHTML = '<p>Intro</p><ul><li>one</li><li>two!</li></ul>'
      await settle()

      expect(panel().parentElement).toBe(blockOf(key('ul1/li2', 'two!')))
      expect(chip().textContent).toContain('tw')
    })

    test.each([
      [ 'outside every block', () => message() ],
      [ 'in thread UI', () => panel() ],
      [ 'nowhere', () => null ],
    ])('is left to the caller when it is %s', async (_name, node) => {
      await mount()
      await open(TWO)

      expect(controller().quoteSelection(quote({ node: node() }))).toBe(false)
    })

    test('is left to the caller before the message is decorated', async () => {
      await mount({ rendered: false })

      expect(controller().quoteSelection(quote({ node: content() }))).toBe(false)
    })
  })

  describe('the thread of a document quote', () => {
    const QUOTE = '<blockquote>the passage</blockquote><p>please shorten</p>'
    const host = (options = {}) => ({ body: QUOTE, ai: false, host: true, userId: 1, ...options })
    const badge = () => Array.from(content().children).find(child => child.matches('.inline-thread-badge--message'))
    const wholePanel = () => Array.from(content().children).find(child => child.dataset.blockKey === MESSAGE_KEY && child.matches('.inline-thread-panel'))

    test('is offered at the end of the message before anyone answered', async () => {
      await mount(host())

      expect(badge().textContent).toBe('💬 Thread')
      expect(content().lastElementChild).toBe(badge())

      badge().click()
      expect(content().lastElementChild).toBe(wholePanel())
      expect(wholePanel().previousElementSibling).toBe(badge())
      // A review here revises the document, whoever wrote the quote.
      expect(Array.from(wholePanel().querySelectorAll('.inline-thread-mode-btn')).map(b => b.dataset.mode)).toEqual([ 'ask', 'review' ])
      expect(input().placeholder).toBe('Follow up…')
      wholePanel().querySelector('[data-mode="review"]').click()
      expect(input().placeholder).toBe('Change the document…')
      // The blocks of the quote itself only take questions.
      expect(Array.from(hover(content().querySelector('p')).children).map(b => b.dataset.mode)).toEqual([ 'ask' ])
    })

    test('posts follow-ups on the message as a whole, continuing its thread', async () => {
      await mount(host({ comments: threadComment(10, MESSAGE_KEY, { userId: 9, ai: true, root: 10 }) }))
      badge().click()
      csrfFetch.mockResolvedValue(response(true, { text: '' }))

      await send('shorter still')

      expect(Object.fromEntries(csrfFetch.mock.calls[0][1].body)).toEqual({
        'comment[content]': 'shorter still', 'comment[quoted_comment_id]': '2', 'comment[inline_anchor]': MESSAGE_KEY,
        'comment[inline_root_id]': '10', 'comment[review_type]': 'question',
      })
      expect(message().querySelector('.inline-thread-detached')).toBeNull()
    })

    test('opens for its author when the answer arrives, until they close it', async () => {
      await mount(host())

      store().insertAdjacentHTML('beforeend', threadComment(10, MESSAGE_KEY, { userId: 9, ai: true, content: '...' }))
      await settle()

      expect(wholePanel().querySelector('#comment_10')).not.toBeNull()
      expect(badge().textContent).toBe('💬 1')
      expect(wholePanel().previousElementSibling).toBe(badge())

      wholePanel().querySelector('.inline-thread-close').click()
      store().insertAdjacentHTML('beforeend', threadComment(11, MESSAGE_KEY, { userId: 9, ai: true }))
      await settle()
      expect(wholePanel()).toBeUndefined()
      expect(badge().textContent).toBe('💬 2')
    })

    test.each([
      [ 'someone else', host({ userId: 5 }), MESSAGE_KEY ],
      [ 'a message that quotes no document', host({ host: false }), MESSAGE_KEY ],
      [ 'an answer in a block thread', host(), key('p1', 'please shorten') ],
    ])('stays folded for %s', async (_name, options, anchor) => {
      await mount(options)

      store().insertAdjacentHTML('beforeend', threadComment(10, anchor, { userId: 9, ai: true }))
      await settle()

      expect(message().querySelector('.inline-thread-panel')).toBeNull()
      expect(message().querySelector('.inline-thread-badge').textContent).toBe('💬 1')
    })

    test('comes back open when the message is rendered anew', async () => {
      await mount(host({ comments: threadComment(10, MESSAGE_KEY, { userId: 9, ai: true }) }))
      badge().click()

      content().innerHTML = QUOTE
      await settle()

      expect(wholePanel().querySelector('#comment_10')).not.toBeNull()
    })

    test('folds when its document review is approved, and marks the badge', async () => {
      const card = '<div class="creative-quote-review" data-proposal-state="draft"><button class="approve"></button></div>'
      const answer = threadComment(10, MESSAGE_KEY, { userId: 9, ai: true })
        .replace('inline-thread:reveal->inline-threads#revealLinked', 'creative-history:applied->inline-threads#changeDecided')
        .replace(/<\/div>$/, `${card}</div>`)
      await mount(host({ comments: answer }))
      badge().click()
      const decide = detail => wholePanel().querySelector('.approve')
        .dispatchEvent(new CustomEvent('creative-history:applied', { bubbles: true, detail }))

      decide({ status: 'rejected' })
      expect(wholePanel()).toBeDefined()
      expect(wholePanel().querySelector('.creative-quote-review').dataset.proposalState).toBe('rejected')
      expect(badge().textContent).toBe('💬 1')

      decide(undefined)
      expect(wholePanel().querySelector('.creative-quote-review').dataset.proposalState).toBe('rejected')

      decide({ status: 'applied' })
      expect(wholePanel()).toBeUndefined()
      expect(badge().textContent).toBe('💬 1 · ✓ Applied')
    })

    test('a decision reported from outside a review card only refreshes the badges', async () => {
      await mount(host({ comments: threadComment(10, MESSAGE_KEY, { userId: 9, ai: true }) }))
      const comment = document.getElementById('comment_10')

      controller().changeDecided({ detail: { status: 'applied' }, target: comment, currentTarget: comment })

      expect(badge().textContent).toBe('💬 1')
    })
  })

  describe('a link to a thread comment', () => {
    const navigator = { notifyProgrammaticScroll: jest.fn() }
    const follow = id => highlightComment.call({ prevMsgNavigator: navigator }, id)
    const linked = () => document.getElementById('comment_10')

    beforeEach(() => {
      Element.prototype.scrollIntoView = jest.fn()
    })

    afterEach(() => {
      delete Element.prototype.scrollIntoView
    })

    test('opens the thread of a message already on the page and shows the comment', async () => {
      await mount({ comments: threadComment(10, TWO) + threadComment(11, ROW) })
      expect(panel()).toBeNull()

      jest.useFakeTimers()
      try {
        follow(10)
        expect(navigator.notifyProgrammaticScroll).toHaveBeenCalled()
        expect(panel().dataset.blockKey).toBe(TWO)
        expect(panel().contains(linked())).toBe(true)
        expect(linked().scrollIntoView).toHaveBeenCalledWith({ behavior: 'auto', block: 'center' })
        expect(linked().classList).toContain('highlight-flash')
        expect(linked().dataset.reveal).toBeUndefined()
        // The message itself is not what the link points at.
        expect(message().classList).not.toContain('highlight-flash')

        jest.advanceTimersByTime(2000)
        expect(linked().classList).not.toContain('highlight-flash')
      } finally {
        jest.useRealTimers()
      }
    })

    test('waits for a message that has not rendered yet', async () => {
      await mount({ rendered: false, comments: threadComment(10, TWO) })

      follow(10)
      expect(panel()).toBeNull()
      expect(linked().scrollIntoView).not.toHaveBeenCalled()

      content().dataset.rendered = 'true'
      content().append(document.createElement('p'))
      await settle()
      expect(panel().contains(linked())).toBe(true)
      expect(linked().scrollIntoView).toHaveBeenCalledTimes(1)
      expect(linked().classList).toContain('highlight-flash')
    })

    test('shows a comment whose block is gone among the detached threads', async () => {
      await mount({ comments: threadComment(10, 'ol9/li9:00000000') })

      follow(10)
      expect(panel()).toBeNull()
      expect(message().querySelector('.inline-thread-detached').contains(linked())).toBe(true)
      expect(linked().scrollIntoView).toHaveBeenCalledTimes(1)
    })

    test('a link to the message itself is highlighted as before', async () => {
      await mount({ comments: threadComment(10, TWO) })

      follow(2)
      expect(message().classList).toContain('highlight-flash')
      expect(panel()).toBeNull()
    })
  })

  describe('deleting a thread comment', () => {
    const remove = () => document.querySelector('#comment_10 .inline-thread-delete')

    test('removes it once confirmed', async () => {
      await mount({ comments: threadComment(10, TWO) })
      await open(TWO)

      confirmDialog.mockResolvedValueOnce(false)
      remove().click()
      await settle()
      expect(confirmDialog).toHaveBeenCalledWith('sure?', { danger: true })
      expect(csrfFetch).not.toHaveBeenCalled()

      confirmDialog.mockResolvedValueOnce(true)
      csrfFetch.mockResolvedValueOnce(response(false))
      remove().click()
      await settle()
      expect(alertDialog).toHaveBeenCalledWith('action failed')
      expect(document.getElementById('comment_10')).not.toBeNull()

      confirmDialog.mockResolvedValueOnce(true)
      csrfFetch.mockResolvedValueOnce(response(true, { status: 204 }))
      remove().click()
      await settle()
      expect(csrfFetch).toHaveBeenLastCalledWith('/comments/10', { method: 'DELETE' })
      expect(document.getElementById('comment_10')).toBeNull()
      expect(panel().querySelector('.inline-thread-panel-title').textContent).toBe('Thread (0)')
      expect(blockOf(TWO).querySelector('.inline-thread-badge')).toBeNull()
    })
  })
})
