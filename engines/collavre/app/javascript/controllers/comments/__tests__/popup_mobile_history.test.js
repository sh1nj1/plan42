/** @jest-environment jsdom */

import { jest } from '@jest/globals'
import '../../../collavre_history'
import PopupMobileHistory from '../popup_mobile_history'

const key = 'collavre:mobile-chat-on-reload'
const marker = 'collavreMobileChat'
const turbo = { restorationIdentifier: 'original', restorationIndex: 1 }
let popup, mobile, back, navigation

beforeEach(() => {
  history.replaceState({ turbo }, '', '/creatives?id=1')
  sessionStorage.clear()
  document.body.dataset.currentUserId = '42'
  popup = {
    dockedMediaQuery: { matches: false },
    element: document.createElement('div'),
    titleTarget: document.createElement('h3'),
    isFullscreen: jest.fn(() => false),
    close: jest.fn(),
    openForCreative: jest.fn(),
    commentIdFromUrl: jest.fn(),
  }
  popup.element.style.display = 'flex'
  Object.assign(popup.element.dataset, { creativeId: '2', canComment: 'true' })
  popup.titleTarget.dataset.originalLabel = 'Chat'
  mobile = new PopupMobileHistory(popup)
  back = jest.spyOn(history, 'back').mockImplementation(() => {})
  navigation = jest.fn(() => [{ type: 'reload' }])
  Object.defineProperty(performance, 'getEntriesByType', { configurable: true, value: navigation })
})

afterEach(() => {
  jest.restoreAllMocks()
  delete performance.getEntriesByType
  delete document.body.dataset.currentUserId
})

function pop(state = { turbo }) {
  const event = new PopStateEvent('popstate', { state })
  const stop = jest.spyOn(event, 'stopImmediatePropagation')
  const handled = mobile.pop(event)
  expect(stop).toHaveBeenCalledTimes(handled ? 1 : 0)
  return handled
}

test('uses one entry, preserves Turbo metadata, and consumes same-page Back', () => {
  const length = history.length
  mobile.open()
  mobile.open()

  expect(history.length).toBe(length + 1)
  expect(history.state).toEqual({ turbo, [marker]: location.href })
  expect(pop(history.state)).toBe(false)
  history.replaceState({ turbo }, '')
  expect(pop()).toBe(true)
  expect(popup.close).toHaveBeenCalledTimes(1)
  mobile.close()
  expect(back).not.toHaveBeenCalled()
})

test('reuses the marked entry when reopening after Turbo restores the page', () => {
  mobile.open()
  const length = history.length
  const restoredState = history.state

  mobile = new PopupMobileHistory(popup)
  mobile.open()
  expect(history.length).toBe(length)
  expect(history.state).toEqual(restoredState)
  expect(mobile.close()).toBe(true)
  expect(back).toHaveBeenCalledTimes(1)

  history.replaceState({ turbo }, '')
  expect(pop()).toBe(true)
  expect(popup.close).toHaveBeenCalledTimes(1)
})

test('direct close goes back once and closes only after traversal', () => {
  mobile.open()
  expect(mobile.close()).toBe(true)
  expect(mobile.close()).toBe(true)
  expect(back).toHaveBeenCalledTimes(1)
  expect(popup.close).not.toHaveBeenCalled()

  history.replaceState({ turbo }, '')
  expect(pop()).toBe(true)
  expect(popup.close).toHaveBeenCalledTimes(1)
  expect(history.state[marker]).toBeUndefined()
  expect(mobile.close()).toBe(false)
})

test.each([false, true])('cleans up a popup after the topic URL changes (reload: %s)', reload => {
  history.replaceState({ turbo }, '', '/creatives?id=1&topic_id=2')
  const originalUrl = location.href
  mobile.open()
  const length = history.length
  history.replaceState(history.state, '', '/creatives?id=1')

  if (reload) {
    mobile.save()
    history.replaceState({ turbo }, '')
    mobile = new PopupMobileHistory(popup)
    expect(mobile.restore()).toBe(true)
  }

  mobile.open()
  expect(history.length).toBe(length)
  expect(mobile.close()).toBe(true)
  expect(back).toHaveBeenCalledTimes(1)

  history.replaceState({ turbo }, '', originalUrl)
  expect(pop()).toBe(true)
  expect(popup.close).toHaveBeenCalledTimes(1)
})

test('lets navigation to another URL through without calling Back', () => {
  mobile.open()
  history.replaceState({}, '', '/creatives?id=3')
  mobile.close()
  expect(pop()).toBe(false)
  expect(back).not.toHaveBeenCalled()
})

test('leaves docked and dedicated fullscreen history alone', () => {
  popup.dockedMediaQuery.matches = true
  mobile.open()
  expect(history.state).toEqual({ turbo })
  popup.dockedMediaQuery.matches = false
  popup.isFullscreen.mockReturnValue(true)
  mobile.open()
  expect(history.state).toEqual({ turbo })
})

test('cleanup after resizing leaves the docked chat open', () => {
  mobile.open()
  popup.dockedMediaQuery.matches = true
  mobile.close()
  history.replaceState({ turbo }, '')
  expect(pop()).toBe(true)
  expect(popup.close).not.toHaveBeenCalled()
})

test('consumes the saved chat and reuses its entry after Turbo initializes', () => {
  mobile.open()
  mobile.save()
  history.replaceState({ turbo }, '')
  const length = history.length
  mobile = new PopupMobileHistory(popup)
  delete popup.element.dataset.creativeId

  expect(mobile.restore()).toBe(true)
  expect(popup.element.dataset).toMatchObject({ creativeId: '2', canComment: 'true', creativeSnippet: 'Chat' })
  expect(popup.openForCreative).toHaveBeenCalledTimes(1)
  expect(history.length).toBe(length)
  expect(history.state[marker]).toBe(location.href)
  expect(sessionStorage.getItem(key)).toBeNull()
  expect(mobile.restore()).toBeUndefined()
})

test('restores the URL comment highlight', () => {
  history.replaceState({ turbo }, '', '/creatives?id=2#comment_456')
  popup.commentIdFromUrl.mockReturnValue('456')
  mobile.save()

  expect(mobile.restore()).toBe(true)
  expect(popup.openForCreative).toHaveBeenCalledWith({ highlightId: '456' })
})

test('restores a chat without a previous entry and adds one', () => {
  delete popup.titleTarget.dataset.originalLabel
  mobile.save()
  const length = history.length

  expect(mobile.restore()).toBe(true)
  expect(popup.element.dataset.creativeSnippet).toBe('')
  expect(history.length).toBe(length + 1)
})

test.each([
  ['different page', () => history.replaceState({}, '', '/creatives?id=3')],
  ['different user', () => { document.body.dataset.currentUserId = '7' }],
  ['copied tab or normal visit', () => navigation.mockReturnValue([{ type: 'navigate' }])],
  ['desktop', () => { popup.dockedMediaQuery.matches = true }],
  ['invalid creative', () => sessionStorage.setItem(key, JSON.stringify({ url: location.href, creativeId: 'wrong' }))],
  ['invalid JSON', () => sessionStorage.setItem(key, '{')],
])('drops the snapshot on %s', (_name, change) => {
  mobile.save()
  change()
  expect(mobile.restore()).toBeUndefined()
  expect(popup.openForCreative).not.toHaveBeenCalled()
  expect(sessionStorage.getItem(key)).toBeNull()
})

test.each([
  ['closed', () => { popup.element.style.display = 'none' }],
  ['desktop', () => { popup.dockedMediaQuery.matches = true }],
  ['empty', () => { delete popup.element.dataset.creativeId }],
])('clears storage when the popup is %s', (_name, change) => {
  mobile.save()
  change()
  mobile.save()
  expect(sessionStorage.getItem(key)).toBeNull()
})

test('tolerates restricted storage', () => {
  jest.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('restricted') })
  jest.spyOn(Storage.prototype, 'getItem').mockImplementation(() => { throw new Error('restricted') })
  expect(() => mobile.save()).not.toThrow()
  expect(mobile.restore()).toBeUndefined()
})


test('saves on pagehide and closes before Turbo caches a mobile popup without going back', () => {
  mobile.connect()
  try {
    document.dispatchEvent(new Event('turbo:before-cache'))
    expect(popup.close).not.toHaveBeenCalled()

    mobile.open()
    window.dispatchEvent(new Event('pagehide'))
    expect(JSON.parse(sessionStorage.getItem(key)).creativeId).toBe('2')

    popup.dockedMediaQuery.matches = true
    document.dispatchEvent(new Event('turbo:before-cache'))
    expect(popup.close).not.toHaveBeenCalled()

    popup.dockedMediaQuery.matches = false
    popup.element.style.display = 'none'
    document.dispatchEvent(new Event('turbo:before-cache'))
    expect(popup.close).not.toHaveBeenCalled()

    popup.element.style.display = 'flex'
    document.dispatchEvent(new Event('turbo:before-cache'))
    expect(popup.close).toHaveBeenCalledWith({ cleanHistory: false })
    expect(back).not.toHaveBeenCalled()
  } finally {
    mobile.disconnect()
  }

  sessionStorage.removeItem(key)
  window.dispatchEvent(new Event('pagehide'))
  expect(sessionStorage.getItem(key)).toBeNull()
  document.dispatchEvent(new Event('turbo:before-cache'))
  expect(popup.close).toHaveBeenCalledTimes(1)
})

test('keeps the target popup open when Turbo caches a promoted frame visit', () => {
  const turbo = window.Turbo
  window.Turbo = { navigator: { currentVisit: { willRender: false } } }
  mobile.connect()
  try {
    mobile.open()
    document.dispatchEvent(new Event('turbo:before-cache'))
    expect(popup.close).not.toHaveBeenCalled()
  } finally {
    mobile.disconnect()
    window.Turbo = turbo
  }
})

test('does not restore without a reload navigation entry', () => {
  mobile.save()
  navigation.mockReturnValue([])
  expect(mobile.restore()).toBeUndefined()

  mobile.save()
  delete performance.getEntriesByType
  expect(mobile.restore()).toBeUndefined()
  expect(popup.openForCreative).not.toHaveBeenCalled()
})


test('disconnecting a replaced controller keeps the current popup registered', () => {
  const replaced = new PopupMobileHistory(popup)
  replaced.connect()
  mobile.connect()
  replaced.disconnect()
  try {
    mobile.open()
    history.replaceState({ turbo }, '')
    window.dispatchEvent(new PopStateEvent('popstate', { state: { turbo } }))
    expect(popup.close).toHaveBeenCalledTimes(1)
  } finally {
    mobile.disconnect()
  }
})
