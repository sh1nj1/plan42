/**
 * @jest-environment jsdom
 */

import { Application } from '@hotwired/stimulus'
import { jest } from '@jest/globals'
import CommentsPopupController from '../popup_controller'

describe('CommentsPopupController resume resync', () => {
  let application
  let controller
  let popup
  let listController
  let now

  const setHidden = hidden => {
    Object.defineProperty(document, 'hidden', { configurable: true, get: () => hidden })
  }

  beforeEach(async () => {
    document.body.innerHTML = `
      <div id="comments-popup" data-controller="comments--popup" style="width: 300px; height: 400px; position: absolute;">
        <h3 data-comments--popup-target="title">Title</h3>
        <div data-comments--popup-target="list">List</div>
      </div>
    `
    application = Application.start()
    application.register('comments--popup', CommentsPopupController)
    await new Promise(resolve => setTimeout(resolve, 0))
    await new Promise(resolve => requestAnimationFrame(resolve))

    popup = document.getElementById('comments-popup')
    controller = application.getControllerForElementAndIdentifier(popup, 'comments--popup')
    listController = { loadInitialComments: jest.fn() }
    Object.defineProperty(controller, 'listController', { configurable: true, value: listController })
    jest.spyOn(controller, '_syncWakeLock').mockImplementation(() => {})

    now = 10_000
    jest.spyOn(Date, 'now').mockImplementation(() => now)
    setHidden(false)
    popup.style.display = 'flex'
  })

  afterEach(() => {
    jest.restoreAllMocks()
    delete document.hidden
    application.stop()
    document.body.innerHTML = ''
  })

  test('focus and visibilitychange on window return reload comments once', () => {
    window.dispatchEvent(new Event('focus'))
    document.dispatchEvent(new Event('visibilitychange'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(1)
    expect(controller._syncWakeLock).toHaveBeenCalledTimes(1)
  })

  test('dedupes regardless of which resume event fires first', () => {
    document.dispatchEvent(new Event('visibilitychange'))
    window.dispatchEvent(new Event('focus'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(1)
  })

  test('reloads again once the dedupe window has passed', () => {
    window.dispatchEvent(new Event('focus'))
    now += 1000
    window.dispatchEvent(new Event('focus'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(2)
  })

  test('online always reloads even right after a focus resync', () => {
    window.dispatchEvent(new Event('focus'))
    window.dispatchEvent(new Event('online'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(2)
  })

  test('online resets the dedupe window for a following focus', () => {
    window.dispatchEvent(new Event('online'))
    window.dispatchEvent(new Event('focus'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(1)
  })

  test('hidden visibilitychange neither reloads nor touches the wake lock', () => {
    setHidden(true)
    document.dispatchEvent(new Event('visibilitychange'))

    expect(listController.loadInitialComments).not.toHaveBeenCalled()
    expect(controller._syncWakeLock).not.toHaveBeenCalled()
  })

  test('closed popup ignores resume signals', () => {
    popup.style.display = 'none'
    window.dispatchEvent(new Event('focus'))
    window.dispatchEvent(new Event('online'))
    document.dispatchEvent(new Event('visibilitychange'))

    expect(listController.loadInitialComments).not.toHaveBeenCalled()
    expect(controller._syncWakeLock).not.toHaveBeenCalled()
  })

  test('a skipped resync while closed does not suppress the next open resync', () => {
    popup.style.display = 'none'
    window.dispatchEvent(new Event('focus'))
    popup.style.display = 'flex'
    window.dispatchEvent(new Event('focus'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(1)
  })

  test('a failed reload lets the next resume signal retry', async () => {
    listController.loadInitialComments.mockResolvedValueOnce(false)
    window.dispatchEvent(new Event('focus'))
    await Promise.resolve()
    await Promise.resolve()
    document.dispatchEvent(new Event('visibilitychange'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(2)
  })

  test('an in-flight or successful reload keeps suppressing duplicates', async () => {
    listController.loadInitialComments.mockResolvedValueOnce(true)
    window.dispatchEvent(new Event('focus'))
    await Promise.resolve()
    await Promise.resolve()
    document.dispatchEvent(new Event('visibilitychange'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(1)
  })

  test('a stale failure does not reopen the window of a newer reload', async () => {
    let failFirst
    listController.loadInitialComments
      .mockReturnValueOnce(new Promise(resolve => { failFirst = () => resolve(false) }))
      .mockReturnValueOnce(new Promise(() => {}))
    window.dispatchEvent(new Event('focus'))
    window.dispatchEvent(new Event('online'))
    failFirst()
    await Promise.resolve()
    await Promise.resolve()
    document.dispatchEvent(new Event('visibilitychange'))

    expect(listController.loadInitialComments).toHaveBeenCalledTimes(2)
  })

  test('tolerates a missing list controller', () => {
    Object.defineProperty(controller, 'listController', { configurable: true, value: null })
    expect(() => window.dispatchEvent(new Event('focus'))).not.toThrow()
  })
})
