import { jest } from '@jest/globals'
import { installSlideChat, slideAncestorIds, slideLabel, slideQuoteText } from '../slide_chat'
import { NAVIGATE_MESSAGE, QUOTE_MESSAGE, READY_MESSAGE, UPDATED_MESSAGE } from '../../lib/slide_chat_messages'

function renderSlideView({ chat = true, ids = '10,11,12', parents = ',10,11', initialIndex = '1' } = {}) {
  document.body.className = ''
  document.body.innerHTML = `
    <div id="slide-view" data-slide-ids="${ids}" data-slide-parent-ids="${parents}" data-initial-index="${initialIndex}">
      <div id="slide-content"><h2>Slide   title</h2> <p>body</p></div>
    </div>
    ${chat ? `<button id="slide-chat-toggle" aria-expanded="false">💬</button>
    <aside id="slide-chat" hidden data-src="/creatives/10/comments/fullscreen?slide_chat=1"
           data-slide-label="Slide %{number}" data-frame-title="Chat">
      <button data-slide-chat-close>×</button>
    </aside>` : ''}
  `
}

function frameOf() {
  return document.querySelector('.slide-chat-frame')
}

// The frame never loads in jsdom; stand in for its window.
function stubFrameWindow() {
  const frameWindow = { postMessage: jest.fn() }
  Object.defineProperty(frameOf(), 'contentWindow', { value: frameWindow })
  return frameWindow
}

// jsdom's MessageEvent only takes a real window as its source.
function messageFrom(source, data, origin = window.location.origin) {
  const event = new window.Event('message')
  Object.defineProperties(event, { data: { value: data }, origin: { value: origin }, source: { value: source } })
  window.dispatchEvent(event)
}

let chat
afterEach(() => {
  chat?.destroy()
  chat = null
  document.body.innerHTML = ''
  document.body.className = ''
})

function install() {
  chat = installSlideChat()
  return chat
}

describe('slideQuoteText', () => {
  test('flattens whitespace and clips long slides', () => {
    const el = document.createElement('div')
    el.textContent = '  one\n\n two   three '
    expect(slideQuoteText(el)).toBe('one two three')
    el.textContent = 'abcdef'
    expect(slideQuoteText(el, 4)).toBe('abc…')
  })

  test('reads nothing from a missing slide', () => {
    expect(slideQuoteText(null)).toBe('')
  })
})

describe('slideLabel', () => {
  test('numbers slides from one, with an English fallback', () => {
    expect(slideLabel('슬라이드 %{number}', 0)).toBe('슬라이드 1')
    expect(slideLabel(undefined, 4)).toBe('Slide 5')
  })
})

describe('installSlideChat', () => {
  test('does nothing without the chat panel', () => {
    renderSlideView({ chat: false })
    expect(install()).toBeNull()
  })

  test('opens the panel with the chat frame and closes it again', () => {
    renderSlideView()
    const api = install()
    const toggle = document.getElementById('slide-chat-toggle')
    const panel = document.getElementById('slide-chat')

    toggle.click()
    expect(api.open).toBe(true)
    expect(panel.hidden).toBe(false)
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(document.body.classList.contains('slide-chat-open')).toBe(true)
    expect(frameOf().getAttribute('src')).toBe('/creatives/10/comments/fullscreen?slide_chat=1')
    expect(frameOf().title).toBe('Chat')

    panel.querySelector('[data-slide-chat-close]').click()
    expect(api.open).toBe(false)
    expect(document.body.classList.contains('slide-chat-open')).toBe(false)

    toggle.click()
    expect(document.querySelectorAll('.slide-chat-frame')).toHaveLength(1)
  })

  test('quotes the slide on screen once the chat is ready', () => {
    renderSlideView()
    install()
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()

    messageFrom(frameWindow, { type: READY_MESSAGE })

    expect(frameWindow.postMessage).toHaveBeenCalledWith({
      type: QUOTE_MESSAGE, creativeId: 11, ancestorIds: ['11', '10'], label: 'Slide 2', text: 'Slide title body',
    }, window.location.origin)
  })

  test('reads a slide\'s ancestors within the deck from the page', () => {
    renderSlideView({ ids: '10,11,12,13', parents: ',10,11,10' })
    expect(slideAncestorIds(document, 12)).toEqual(['12', '11', '10'])
    expect(slideAncestorIds(document, 13)).toEqual(['13', '10'])
    expect(slideAncestorIds(document, 99)).toEqual([])

    renderSlideView({ ids: '10,11', parents: '11,10' })
    expect(slideAncestorIds(document, 10)).toEqual(['10', '11'])

    document.body.innerHTML = ''
    expect(slideAncestorIds(document, 10)).toEqual([])
  })

  test('falls back to the slide label for a slide without text', () => {
    renderSlideView({ ids: '10', initialIndex: '0' })
    document.getElementById('slide-content').innerHTML = '<img src="/a.png">'
    install()
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()

    messageFrom(frameWindow, { type: READY_MESSAGE })

    expect(frameWindow.postMessage.mock.calls[0][0]).toMatchObject({ creativeId: 10, text: 'Slide 1' })
  })

  test('follows the slide view while open, and waits while closed', () => {
    renderSlideView()
    install()
    const toggle = document.getElementById('slide-chat-toggle')
    toggle.click()
    const frameWindow = stubFrameWindow()
    messageFrom(frameWindow, { type: READY_MESSAGE })
    frameWindow.postMessage.mockClear()

    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 12, index: 2, total: 3 } }))
    expect(frameWindow.postMessage.mock.calls[0][0]).toMatchObject({ creativeId: 12, label: 'Slide 3' })

    toggle.click()
    frameWindow.postMessage.mockClear()
    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 10, index: 0, total: 3 } }))
    expect(frameWindow.postMessage).not.toHaveBeenCalled()

    // A ready chat in a closed panel keeps quiet too.
    messageFrom(frameWindow, { type: READY_MESSAGE })
    expect(frameWindow.postMessage).not.toHaveBeenCalled()

    toggle.click()
    expect(frameWindow.postMessage.mock.calls[0][0]).toMatchObject({ creativeId: 10 })
  })

  test('reloads the slide when the chat reports it changed', () => {
    renderSlideView()
    install()
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()
    const reload = jest.fn()
    document.addEventListener('slide-view:reload', reload)

    messageFrom(frameWindow, { type: UPDATED_MESSAGE, creativeIds: [ '99' ] })
    messageFrom(frameWindow, { type: UPDATED_MESSAGE })
    expect(reload).not.toHaveBeenCalled()
    messageFrom(frameWindow, { type: UPDATED_MESSAGE, creativeIds: [ '11' ] })
    expect(reload).toHaveBeenCalledTimes(1)
    messageFrom(frameWindow, { type: UPDATED_MESSAGE, all: true })
    expect(reload).toHaveBeenCalledTimes(2)
    messageFrom(frameWindow, { type: 'other' })
    messageFrom(frameWindow, null)
    expect(reload).toHaveBeenCalledTimes(2)

    document.removeEventListener('slide-view:reload', reload)
  })

  test('pages the slide view when ← / → is pressed in the chat', () => {
    renderSlideView()
    install()
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()
    const steps = []
    const record = event => steps.push(event.detail.step)
    document.addEventListener('slide-view:navigate', record)

    messageFrom(frameWindow, { type: NAVIGATE_MESSAGE, step: 1 })
    messageFrom(frameWindow, { type: NAVIGATE_MESSAGE, step: -1 })
    messageFrom(frameWindow, { type: NAVIGATE_MESSAGE, step: 5 })
    messageFrom(frameWindow, { type: NAVIGATE_MESSAGE })
    expect(steps).toEqual([ 1, -1 ])

    document.removeEventListener('slide-view:navigate', record)
  })

  test('ignores messages from other origins, other windows, or before the frame exists', () => {
    renderSlideView()
    install()
    const reload = jest.fn()
    document.addEventListener('slide-view:reload', reload)

    messageFrom(window, { type: UPDATED_MESSAGE, all: true })
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()
    messageFrom(frameWindow, { type: UPDATED_MESSAGE, all: true }, 'https://evil.example')
    messageFrom(window, { type: UPDATED_MESSAGE, all: true })

    expect(reload).not.toHaveBeenCalled()
    document.removeEventListener('slide-view:reload', reload)
  })

  test('titles the frame blank when the panel has no title', () => {
    renderSlideView()
    delete document.getElementById('slide-chat').dataset.frameTitle
    install()
    document.getElementById('slide-chat-toggle').click()
    expect(frameOf().title).toBe('')
  })

  test('installs itself once the page has loaded', () => {
    renderSlideView()
    document.dispatchEvent(new window.Event('DOMContentLoaded'))
    document.getElementById('slide-chat-toggle').click()
    expect(document.getElementById('slide-chat').hidden).toBe(false)
  })

  test('has no slide to quote on an empty deck', () => {
    renderSlideView({ ids: '' })
    install()
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()

    messageFrom(frameWindow, { type: READY_MESSAGE })
    expect(frameWindow.postMessage).not.toHaveBeenCalled()
  })

  test('reads a missing or bad initial index as the first slide', () => {
    renderSlideView({ initialIndex: 'x' })
    document.querySelector('#slide-view').removeAttribute('data-initial-index')
    install()
    document.getElementById('slide-chat-toggle').click()
    const frameWindow = stubFrameWindow()

    messageFrom(frameWindow, { type: READY_MESSAGE })
    expect(frameWindow.postMessage.mock.calls[0][0]).toMatchObject({ creativeId: 10, label: 'Slide 1' })
  })
})
