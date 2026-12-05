/** @jest-environment jsdom */

import { jest } from '@jest/globals'
import { enterDockedMode, saveDockedChat } from '../popup_docked_mode'

const key = 'collavre:docked-chat-on-reload:1'
let popup
let navigationEntries

beforeEach(() => {
  jest.useFakeTimers()
  document.body.dataset.currentUserId = '1'
  window.history.replaceState({}, '', '/creatives?id=1')
  navigationEntries = jest.fn().mockReturnValue([{ type: 'reload' }])
  Object.defineProperty(performance, 'getEntriesByType', { configurable: true, value: navigationEntries })
  const element = document.body.appendChild(document.createElement('div'))
  Object.assign(element.dataset, { creativeId: '3', canComment: 'true', dockedEmptyText: 'Select a chat' })
  popup = {
    element,
    titleTarget: { dataset: { originalLabel: 'Test' } },
    isDocked: jest.fn().mockReturnValue(true),
    isFullscreen: jest.fn().mockReturnValue(false),
    showPopup: jest.fn(),
    openForCreative: jest.fn(),
    commentIdFromUrl: jest.fn(),
    hasListTarget: true,
    listTarget: document.createElement('div'),
  }
})

afterEach(() => {
  popup.element.remove()
  delete document.body.dataset.currentUserId
  sessionStorage.clear()
  delete performance.getEntriesByType
  jest.restoreAllMocks()
  jest.useRealTimers()
})

test('recovers the same tab’s docked chat before opening topics', () => {
  saveDockedChat(popup)
  popup.element.dataset.creativeId = '1'
  enterDockedMode(popup, { restore: true })
  jest.runAllTimers()

  expect(popup.element.dataset).toMatchObject({ creativeId: '3', canComment: 'true', creativeSnippet: 'Test' })
  expect(sessionStorage.getItem(key)).toBeNull()
  expect(popup.openForCreative).toHaveBeenCalledTimes(1)
})

test.each([
  ['/creatives?id=2', 'reload'],
  ['/creatives?id=1', 'navigate'],
  ['/creatives?id=1&topic_id=4', 'reload'],
  ['/creatives?id=1&comment_id=4', 'reload'],
])('uses the rendered chat when visiting %s via %s', (url, type) => {
  if (url.includes('&')) window.history.replaceState({}, '', url)
  saveDockedChat(popup)
  window.history.replaceState({}, '', url)
  navigationEntries.mockReturnValue([{ type }])
  popup.element.dataset.creativeId = '1'

  enterDockedMode(popup, { restore: true })
  expect(popup.element.dataset.creativeId).toBe('1')
})

test('keeps the workspace’s empty state when storage contains malformed data', () => {
  sessionStorage.setItem(key, '{')
  popup.element.dataset.creativeId = ''

  enterDockedMode(popup, { restore: true })
  expect(popup.listTarget.textContent).toBe('Select a chat')
  expect(popup.openForCreative).not.toHaveBeenCalled()
})

test('does not save fullscreen or floating chats', () => {
  popup.isFullscreen.mockReturnValue(true)
  saveDockedChat(popup)
  popup.isFullscreen.mockReturnValue(false)
  popup.isDocked.mockReturnValue(false)
  saveDockedChat(popup)

  expect(sessionStorage.getItem(key)).toBeNull()
})

test('can leave the page when session storage is blocked', () => {
  jest.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('Storage blocked') })
  expect(() => saveDockedChat(popup)).not.toThrow()
})
