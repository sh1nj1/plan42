import { jest } from '@jest/globals'
import {
  CREATIVE_SYNCED_EVENT,
  EMBEDDED_CLASS,
  installSlideChatBridge,
  routePopupClose,
  slideNavigator,
  isSlideChatFrame,
  slideChatForm,
  slideStep,
  syncedCreativeIds,
} from '../slide_chat_bridge'
import {
  CLOSE_MESSAGE, NAVIGATE_MESSAGE, QUOTE_MESSAGE, READY_MESSAGE, REVEAL_CLEAR_MESSAGE, REVEAL_MESSAGE, UPDATED_MESSAGE,
} from '../slide_chat_messages'
import { creativeNavigator } from '../creative_navigation'

const ORIGIN = window.location.origin

// The chat page as it runs inside the slide view's panel: jsdom's own window
// is top-level, so stand in for one with a parent.
function frameWindow({ search = '?slide_chat=1', form = null } = {}) {
  const parent = { postMessage: jest.fn() }
  return {
    parent,
    document,
    location: { search, origin: ORIGIN },
    addEventListener: window.addEventListener.bind(window),
    Stimulus: { getControllerForElementAndIdentifier: jest.fn(() => form) },
  }
}

function renderPopup(display = 'flex') {
  document.body.innerHTML = `<div id="comments-popup" style="display:${display}"></div>`
}

// jsdom's MessageEvent only takes a real window as its source.
function messageFrom(source, data, origin = ORIGIN) {
  const event = new window.Event('message')
  Object.defineProperties(event, { data: { value: data }, origin: { value: origin }, source: { value: source } })
  window.dispatchEvent(event)
}

let bridge
afterEach(() => {
  bridge?.destroy()
  bridge = null
  document.body.innerHTML = ''
  document.documentElement.classList.remove(EMBEDDED_CLASS)
})

describe('isSlideChatFrame', () => {
  test('only a framed page opened for the slide chat', () => {
    expect(isSlideChatFrame()).toBe(false)
    expect(isSlideChatFrame(window)).toBe(false)
    expect(isSlideChatFrame(frameWindow())).toBe(true)
    expect(isSlideChatFrame(frameWindow({ search: '?slide_chat=0' }))).toBe(false)
  })
})

describe('slideChatForm', () => {
  test('is the chat form once the popup is open on a creative', () => {
    const form = { creativeId: '3' }
    expect(slideChatForm()).toBeNull()
    expect(slideChatForm(frameWindow({ form }))).toBeNull()
    renderPopup('none')
    expect(slideChatForm(frameWindow({ form }))).toBeNull()
    renderPopup()
    expect(slideChatForm(frameWindow({ form: { creativeId: null } }))).toBeNull()
    expect(slideChatForm({ ...frameWindow(), Stimulus: undefined })).toBeNull()
    expect(slideChatForm(frameWindow({ form }))).toBe(form)
  })
})

describe('syncedCreativeIds', () => {
  test('lists every id the slide view may know the creative by', () => {
    expect(syncedCreativeIds(null)).toEqual([])
    expect(syncedCreativeIds({ id: 4, linked_id: 9, origin_id: null })).toEqual([ '4', '9' ])
  })
})

describe('slideStep', () => {
  const key = (keyName, target, init = {}) => ({ key: keyName, target, defaultPrevented: false, ...init })
  const field = (tagName, value = '') => ({ tagName, value })

  test('pages by ← / → outside text fields and in empty ones', () => {
    expect(slideStep(key('ArrowRight', document.body))).toBe(1)
    expect(slideStep(key('ArrowLeft', null))).toBe(-1)
    expect(slideStep(key('ArrowLeft', field('TEXTAREA')))).toBe(-1)
    expect(slideStep(key('ArrowRight', field('INPUT')))).toBe(1)
    expect(slideStep(key('ArrowRight', { isContentEditable: true, textContent: '' }))).toBe(1)
  })

  test('leaves the arrows to text being written', () => {
    expect(slideStep(key('ArrowLeft', field('TEXTAREA', 'typo')))).toBe(0)
    expect(slideStep(key('ArrowRight', { isContentEditable: true, textContent: 'x' }))).toBe(0)
    expect(slideStep(key('ArrowRight', field('SELECT')))).toBe(0)
  })

  test('ignores other keys, modified arrows, composition and handled keys', () => {
    const body = document.body
    expect(slideStep(key('ArrowUp', body))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { altKey: true }))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { ctrlKey: true }))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { metaKey: true }))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { shiftKey: true }))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { isComposing: true }))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { keyCode: 229 }))).toBe(0)
    expect(slideStep(key('ArrowLeft', body, { defaultPrevented: true }))).toBe(0)
  })
})

describe('installSlideChatBridge', () => {
  test('stays out of pages outside the slide chat', () => {
    expect(installSlideChatBridge()).toBeNull()
    expect(installSlideChatBridge(window)).toBeNull()
    expect(document.documentElement.classList.contains(EMBEDDED_CLASS)).toBe(false)
  })

  test('marks the page as embedded', () => {
    bridge = installSlideChatBridge(frameWindow())
    expect(document.documentElement.classList.contains(EMBEDDED_CLASS)).toBe(true)
  })

  test('quotes the slide the parent sends', () => {
    renderPopup()
    const quotes = []
    const form = {
      creativeId: '3',
      textareaTarget: document.createElement('textarea'),
      _reviewStore: { quotes, saveTextarea: jest.fn() },
      element: document.createElement('div'),
      submitTarget: document.createElement('button'),
      appendReviewQuote: jest.fn((commentId, text, options) => quotes.push({ id: 1, text, ...options })),
    }
    const win = frameWindow({ form })
    bridge = installSlideChatBridge(win)

    messageFrom(win.parent, { type: QUOTE_MESSAGE, creativeId: 11, ancestorIds: ['11', '10'], text: 'Title', label: 'Slide 2' })

    expect(form.appendReviewQuote).toHaveBeenCalledWith(null, 'Title', { type: 'review', creativeId: 11, label: 'Slide 2', ancestorIds: ['11', '10'] })
  })

  test('ignores other messages, origins and windows', () => {
    renderPopup()
    const form = { creativeId: '3', appendReviewQuote: jest.fn() }
    const win = frameWindow({ form })
    bridge = installSlideChatBridge(win)

    messageFrom(win.parent, { type: 'other' })
    messageFrom(win.parent, null)
    messageFrom(win.parent, { type: QUOTE_MESSAGE, creativeId: 1, text: 'x' }, 'https://evil.example')
    messageFrom(window, { type: QUOTE_MESSAGE, creativeId: 1, text: 'x' })

    expect(form.appendReviewQuote).not.toHaveBeenCalled()
  })

  test('drops a quote that arrives before the chat opened', () => {
    const win = frameWindow({ form: null })
    bridge = installSlideChatBridge(win)
    expect(() => messageFrom(win.parent, { type: QUOTE_MESSAGE, creativeId: 1, text: 'x' })).not.toThrow()
  })

  test('reports synced creatives and applied changes to the slide view', () => {
    const win = frameWindow()
    bridge = installSlideChatBridge(win)

    document.dispatchEvent(new window.CustomEvent(CREATIVE_SYNCED_EVENT, { detail: { creative: { id: 4, origin_id: 2 } } }))
    document.dispatchEvent(new window.CustomEvent(CREATIVE_SYNCED_EVENT, { detail: {} }))
    document.dispatchEvent(new window.CustomEvent('creative-history:applied', { bubbles: true }))

    expect(win.parent.postMessage.mock.calls).toEqual([
      [{ type: UPDATED_MESSAGE, creativeIds: [ '4', '2' ] }, ORIGIN],
      [{ type: UPDATED_MESSAGE, all: true }, ORIGIN],
    ])
  })

  test('asks for the slide quote whenever a conversation loads', () => {
    const win = frameWindow({ form: { creativeId: '3' } })
    bridge = installSlideChatBridge(win)

    document.dispatchEvent(new window.CustomEvent('comments--list:loaded'))
    expect(win.parent.postMessage).not.toHaveBeenCalled()

    renderPopup()
    document.dispatchEvent(new window.CustomEvent('comments--list:loaded'))
    expect(win.parent.postMessage).toHaveBeenCalledWith({ type: READY_MESSAGE, sent: false }, ORIGIN)
  })

  test.each([
    'comments--form:submit-settled',
    'comments--form:review-resumed',
  ])('asks for the slide quote again after %s (a send, or an edit or command ending)', (eventName) => {
    const win = frameWindow({ form: { creativeId: '3' } })
    bridge = installSlideChatBridge(win)
    renderPopup()

    document.getElementById('comments-popup').dispatchEvent(new window.CustomEvent(eventName))
    expect(win.parent.postMessage).toHaveBeenCalledWith({ type: READY_MESSAGE, sent: true }, ORIGIN)
  })

  test('quotes a part of the slide picked in the slide view', () => {
    renderPopup()
    const quotes = []
    const form = {
      creativeId: '3',
      textareaTarget: document.createElement('textarea'),
      _reviewStore: { quotes, saveTextarea: jest.fn() },
      element: document.createElement('div'),
      submitTarget: document.createElement('button'),
      appendReviewQuote: jest.fn((commentId, text, options) => quotes.push({ id: 1, text, ...options })),
    }
    const win = frameWindow({ form })
    bridge = installSlideChatBridge(win)
    const ranges = [ { id: 11, start: 0, end: 5, text: 'Title' } ]

    messageFrom(win.parent, {
      type: QUOTE_MESSAGE, creativeId: 11, ancestorIds: [ '11' ], text: 'Title', label: 'Slide 2',
      selection: { kind: 'question', ranges },
    })

    expect(form.appendReviewQuote).toHaveBeenCalledWith(null, 'Title', {
      type: 'question', creativeId: 11, label: 'Slide 2', ancestorIds: [ '11' ], ranges,
    })
  })

  test('closes the slide view\'s panel from the chat\'s close button', () => {
    const win = frameWindow()
    bridge = installSlideChatBridge(win)
    document.body.innerHTML = '<button id="close-comments-btn"><span>×</span></button><button id="other">x</button>'
    const closed = jest.fn()
    document.getElementById('close-comments-btn').addEventListener('click', closed)

    document.querySelector('#close-comments-btn span').click()
    document.getElementById('other').click()
    document.dispatchEvent(new window.Event('click'))

    expect(closed).not.toHaveBeenCalled()
    expect(win.parent.postMessage.mock.calls).toEqual([ [ { type: CLOSE_MESSAGE }, ORIGIN ] ])
  })

  test('asks the slide view to page on ← / → from an empty chat input', () => {
    const win = frameWindow()
    bridge = installSlideChatBridge(win)
    document.body.innerHTML = '<textarea></textarea>'
    const textarea = document.querySelector('textarea')
    const press = (keyName) => {
      const event = new window.KeyboardEvent('keydown', { key: keyName, bubbles: true, cancelable: true })
      textarea.dispatchEvent(event)
      return event
    }

    expect(press('ArrowRight').defaultPrevented).toBe(true)
    press('ArrowLeft')
    textarea.value = 'feedback'
    expect(press('ArrowLeft').defaultPrevented).toBe(false)
    press('Enter')

    expect(win.parent.postMessage.mock.calls).toEqual([
      [{ type: NAVIGATE_MESSAGE, step: 1 }, ORIGIN],
      [{ type: NAVIGATE_MESSAGE, step: -1 }, ORIGIN],
    ])
  })
})

describe('routePopupClose', () => {
  test('every popup close closes the slide view\'s panel, once installed', () => {
    renderPopup()
    const popup = { close: jest.fn() }
    const win = { document, Stimulus: { getControllerForElementAndIdentifier: jest.fn(() => popup) } }
    const post = jest.fn()

    routePopupClose(win, post)
    routePopupClose(win, post)
    popup.close({ cleanHistory: true })

    expect(win.Stimulus.getControllerForElementAndIdentifier).toHaveBeenCalledWith(document.getElementById('comments-popup'), 'comments--popup')
    expect(post.mock.calls).toEqual([ [ { type: CLOSE_MESSAGE } ] ])
    expect(popup.close).toBe(popup.slideChatClose)
  })

  test('does nothing without the popup or its controller', () => {
    const post = jest.fn()
    document.body.innerHTML = ''
    expect(() => routePopupClose({ document }, post)).not.toThrow()
    renderPopup()
    routePopupClose({ document, Stimulus: { getControllerForElementAndIdentifier: () => null } }, post)
    expect(post).not.toHaveBeenCalled()
  })

  test('the bridge routes the popup\'s close once the chat opens', () => {
    renderPopup()
    const form = { creativeId: '7', close: jest.fn() }
    const win = frameWindow({ form })
    bridge = installSlideChatBridge(win)

    document.dispatchEvent(new window.CustomEvent('comments--list:loaded'))
    form.close()

    expect(win.parent.postMessage).toHaveBeenLastCalledWith({ type: CLOSE_MESSAGE }, ORIGIN)
  })
})

describe('slideNavigator', () => {
  test('asks the slide view to show quoted creatives, and to drop them', () => {
    const post = jest.fn()
    const navigator = slideNavigator(post)
    const quotes = [
      { kind: 'creative', text: 'beta', ranges: [ { id: 5, start: 0, end: 4 } ], scopeId: 4 },
      { kind: 'creative', text: 'gamma', scopeId: 4 },
      { kind: 'comment', text: 'hi', scopeId: 70 },
    ]

    expect(navigator.reveal(quotes, { payload: { url: '/creatives/4' } })).toBe(true)
    expect(navigator.reveal([ quotes[1] ])).toBe(true)
    navigator.clear()

    expect(post.mock.calls).toEqual([
      [ { type: REVEAL_MESSAGE, creativeIds: [ '5', '4' ], url: '/creatives/4', quotes: [
        { text: 'beta', ranges: [ { id: 5, start: 0, end: 4 } ] },
        { text: 'gamma', ranges: [] },
      ] } ],
      [ { type: REVEAL_MESSAGE, creativeIds: [ '4' ], url: null, quotes: [ { text: 'gamma', ranges: [] } ] } ],
      [ { type: REVEAL_CLEAR_MESSAGE } ],
    ])
  })

  test('leaves chat-message quotes to the chat', () => {
    const post = jest.fn()
    expect(slideNavigator(post).reveal([ { kind: 'comment', scopeId: 70 } ], {})).toBe(false)
    expect(post).not.toHaveBeenCalled()
  })

  test('is the chat\'s navigator while the bridge is installed', () => {
    const win = frameWindow()
    bridge = installSlideChatBridge(win)
    creativeNavigator().reveal([ { kind: 'creative', scopeId: 4 } ], {})
    expect(win.parent.postMessage).toHaveBeenCalledWith(expect.objectContaining({ type: REVEAL_MESSAGE }), ORIGIN)

    bridge.destroy()
    bridge = null
    expect(creativeNavigator()).toBeNull()
  })
})
