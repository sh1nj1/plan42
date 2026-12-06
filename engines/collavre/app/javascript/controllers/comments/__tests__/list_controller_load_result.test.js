/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import CommentsListController from '../list_controller'

// loadInitialComments reports its outcome so callers (the popup's resume
// resync) can tell a failed reload from an in-flight or successful one.
const buildController = (fetchComments) => {
  const controller = Object.create(CommentsListController.prototype)
  controller.creativeId = '42'
  controller.currentTopicId = ''
  controller.selection = new Set()
  controller._loadCommentsVersion = 0
  controller.prevMsgNavigator = { reset: jest.fn() }
  Object.defineProperties(controller, {
    element: { value: document.createElement('div') },
    listTarget: { value: document.createElement('div') },
    popupController: { value: null },
    formController: { value: null },
  })
  controller.fetchComments = fetchComments
  controller.scrollToBottom = jest.fn()
  controller.reportRenderedAllTopics = jest.fn()
  controller.markCommentsRead = jest.fn()
  return controller
}

describe('CommentsListController#loadInitialComments result', () => {
  test('resolves true after rendering the list', async () => {
    const controller = buildController(jest.fn().mockResolvedValue('<div class="comment-item"></div>'))

    await expect(controller.loadInitialComments()).resolves.toBe(true)
    expect(controller.initialLoadComplete).toBe(true)
  })

  test('resolves false after rendering a load error', async () => {
    const message = 'Could not load "Today < Tomorrow & Saturday"'
    const controller = buildController(jest.fn().mockRejectedValue(new Error(message)))

    await expect(controller.loadInitialComments()).resolves.toBe(false)
    expect(controller.listTarget.querySelector('.comments-list-error').textContent).toBe(message)
  })

  test('resolves undefined when a newer reload superseded a failed one', async () => {
    let rejectFirst
    const fetchComments = jest.fn()
      .mockImplementationOnce(() => new Promise((_resolve, reject) => { rejectFirst = reject }))
      .mockImplementationOnce(() => new Promise(() => {}))
    const controller = buildController(fetchComments)

    const first = controller.loadInitialComments()
    controller.loadInitialComments()
    rejectFirst(new Error('stale'))

    await expect(first).resolves.toBeUndefined()
    expect(controller.listTarget.querySelector('.comments-list-error')).toBeNull()
  })
})
