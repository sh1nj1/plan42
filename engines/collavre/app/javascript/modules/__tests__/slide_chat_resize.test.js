import { jest } from '@jest/globals'
import {
  MIN_CHAT_WIDTH, STORAGE_KEY, chatWidthBounds, clampChatWidth, installSlideChatResize,
} from '../slide_chat_resize'

const VIEWPORT = 1600

function render() {
  document.body.innerHTML = `
    <aside id="slide-chat"><div class="slide-chat-divider" role="separator" tabindex="0"></div></aside>
  `
  return {
    panel: document.getElementById('slide-chat'),
    divider: document.querySelector('.slide-chat-divider'),
  }
}

function pointer(type, target, { pointerId = 1, clientX = 0, button = 0 } = {}) {
  const event = new window.Event(type, { bubbles: true, cancelable: true })
  Object.assign(event, { pointerId, clientX, button })
  target.dispatchEvent(event)
  return event
}

function key(target, keyName, options = {}) {
  const event = new window.KeyboardEvent('keydown', { key: keyName, bubbles: true, cancelable: true, ...options })
  target.dispatchEvent(event)
  return event
}

const chatWidth = () => document.body.style.getPropertyValue('--slide-chat-width')

let resize
beforeEach(() => {
  window.innerWidth = VIEWPORT
  window.localStorage.clear()
})
afterEach(() => {
  resize?.destroy()
  resize = null
  document.body.innerHTML = ''
  document.body.removeAttribute('style')
  document.body.className = ''
  jest.restoreAllMocks()
})

describe('chat width bounds', () => {
  test('keep the chat readable and leave room for the slide', () => {
    expect(chatWidthBounds(1600)).toEqual({ min: MIN_CHAT_WIDTH, max: 1200 })
    expect(chatWidthBounds(1000)).toEqual({ min: MIN_CHAT_WIDTH, max: 680 })
    expect(chatWidthBounds(500)).toEqual({ min: MIN_CHAT_WIDTH, max: MIN_CHAT_WIDTH })
  })

  test('clamp a width into them', () => {
    expect(clampChatWidth(100, 1600)).toBe(MIN_CHAT_WIDTH)
    expect(clampChatWidth(5000, 1600)).toBe(1200)
    expect(clampChatWidth(600.4, 1600)).toBe(600)
  })
})

describe('installSlideChatResize', () => {
  test('does nothing without a divider', () => {
    document.body.innerHTML = '<aside id="slide-chat"></aside>'
    expect(installSlideChatResize(document, window, document.getElementById('slide-chat'))).toBeNull()
  })

  test('leaves the stylesheet default alone until a width is chosen', () => {
    const { panel, divider } = render()
    jest.spyOn(panel, 'getBoundingClientRect').mockReturnValue({ width: 504.2 })
    resize = installSlideChatResize(document, window, panel)

    expect(chatWidth()).toBe('')
    expect(divider.getAttribute('aria-valuenow')).toBe('504')
    expect(divider.getAttribute('aria-valuemin')).toBe(String(MIN_CHAT_WIDTH))
    expect(divider.getAttribute('aria-valuemax')).toBe('1200')
  })

  test('applies a remembered width, refitted to the window', () => {
    window.localStorage.setItem(STORAGE_KEY, '700')
    const { panel, divider } = render()
    resize = installSlideChatResize(document, window, panel)
    expect(chatWidth()).toBe('700px')
    expect(divider.getAttribute('aria-valuenow')).toBe('700')

    window.innerWidth = 900
    window.dispatchEvent(new window.Event('resize'))
    expect(chatWidth()).toBe('580px')
    expect(divider.getAttribute('aria-valuemax')).toBe('580')

    // Widening the window again restores the chosen split, not the fitted one.
    window.innerWidth = 600
    window.dispatchEvent(new window.Event('resize'))
    expect(chatWidth()).toBe('320px')
    window.innerWidth = VIEWPORT
    window.dispatchEvent(new window.Event('resize'))
    expect(chatWidth()).toBe('700px')
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe('700')
  })

  test('ignores a stored width that is not a number, or storage that fails', () => {
    window.localStorage.setItem(STORAGE_KEY, 'wide')
    const { panel } = render()
    resize = installSlideChatResize(document, window, panel)
    expect(chatWidth()).toBe('')
    resize.destroy()

    const denied = () => { throw new Error('denied') }
    const setItem = jest.fn(denied)
    jest.spyOn(window, 'localStorage', 'get').mockReturnValue({ getItem: denied, setItem })
    resize = installSlideChatResize(document, window, panel)
    expect(chatWidth()).toBe('')
    expect(() => key(panel.querySelector('.slide-chat-divider'), 'Home')).not.toThrow()
    expect(setItem).toHaveBeenCalled()
    expect(chatWidth()).toBe('1200px')
  })

  test('drags the divider to resize the chat and remembers the width', () => {
    const { panel, divider } = render()
    divider.setPointerCapture = jest.fn()
    divider.releasePointerCapture = jest.fn()
    resize = installSlideChatResize(document, window, panel)

    const down = pointer('pointerdown', divider, { clientX: 1100 })
    expect(down.defaultPrevented).toBe(true)
    expect(divider.setPointerCapture).toHaveBeenCalledWith(1)
    expect(document.body.classList.contains('slide-chat-resizing')).toBe(true)

    pointer('pointermove', divider, { clientX: 1000 })
    expect(chatWidth()).toBe('600px')
    expect(divider.getAttribute('aria-valuenow')).toBe('600')
    // Past the bounds, the width stops at them.
    pointer('pointermove', divider, { clientX: 1500 })
    expect(chatWidth()).toBe(`${MIN_CHAT_WIDTH}px`)
    // Another pointer does not move it.
    pointer('pointermove', divider, { pointerId: 2, clientX: 900 })
    expect(chatWidth()).toBe(`${MIN_CHAT_WIDTH}px`)
    pointer('pointerup', divider, { pointerId: 2 })
    expect(document.body.classList.contains('slide-chat-resizing')).toBe(true)

    pointer('pointermove', divider, { clientX: 800 })
    pointer('pointerup', divider, { clientX: 800 })
    expect(divider.releasePointerCapture).toHaveBeenCalledWith(1)
    expect(document.body.classList.contains('slide-chat-resizing')).toBe(false)
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe('800')

    // Moving without a drag in progress does nothing.
    pointer('pointermove', divider, { clientX: 1000 })
    expect(chatWidth()).toBe('800px')
  })

  test('a click without a move, a cancelled drag, or another button changes nothing', () => {
    const { panel, divider } = render()
    resize = installSlideChatResize(document, window, panel)

    pointer('pointerdown', divider, { button: 2 })
    expect(document.body.classList.contains('slide-chat-resizing')).toBe(false)

    pointer('pointerdown', divider, { clientX: 1100 })
    pointer('pointercancel', divider)
    expect(document.body.classList.contains('slide-chat-resizing')).toBe(false)
    expect(window.localStorage.getItem(STORAGE_KEY)).toBeNull()
    expect(chatWidth()).toBe('')
  })

  test('resizes with the arrow keys, Home and End', () => {
    const { panel, divider } = render()
    jest.spyOn(panel, 'getBoundingClientRect').mockReturnValue({ width: 504 })
    resize = installSlideChatResize(document, window, panel)

    const deckKeys = jest.fn()
    window.addEventListener('keydown', deckKeys)
    expect(key(divider, 'ArrowLeft').defaultPrevented).toBe(true)
    window.removeEventListener('keydown', deckKeys)
    expect(deckKeys).not.toHaveBeenCalled()
    expect(chatWidth()).toBe('520px')
    key(divider, 'ArrowRight', { shiftKey: true })
    expect(chatWidth()).toBe('456px')
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe('456')
    key(divider, 'Home')
    expect(chatWidth()).toBe('1200px')
    key(divider, 'End')
    expect(chatWidth()).toBe(`${MIN_CHAT_WIDTH}px`)
    expect(divider.getAttribute('aria-valuenow')).toBe(String(MIN_CHAT_WIDTH))

    expect(key(divider, 'Enter').defaultPrevented).toBe(false)
    expect(chatWidth()).toBe(`${MIN_CHAT_WIDTH}px`)
  })

  test('stops listening and ends a drag once destroyed', () => {
    const { panel, divider } = render()
    resize = installSlideChatResize(document, window, panel)
    pointer('pointerdown', divider, { clientX: 1100 })

    resize.destroy()
    expect(document.body.classList.contains('slide-chat-resizing')).toBe(false)
    pointer('pointermove', divider, { clientX: 1000 })
    key(divider, 'ArrowLeft')
    expect(chatWidth()).toBe('')
  })
})
