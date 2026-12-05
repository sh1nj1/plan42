/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

const createTopicWithComments = jest.fn()
const saveLastTopic = jest.fn()

jest.unstable_mockModule('../../../lib/api/topics', () => ({
  fetchNextTopicName: jest.fn(),
  createTopicWithComments,
  saveLastTopic,
}))

const { Application } = await import('@hotwired/stimulus')
const TopicsController = (await import('../topics_controller')).default

describe('TopicsController user-created topic scrolling', () => {
  let application
  let controller
  let reloadPickAtSave
  let interruptionStatesAtLoad

  beforeEach(async () => {
    document.head.innerHTML = '<meta name="csrf-token" content="test-csrf">'
    document.body.innerHTML = `
      <div id="topics" data-controller="comments--topics">
        <div data-comments--topics-target="list"></div>
      </div>
    `

    application = Application.start()
    application.register('comments--topics', TopicsController)
    await new Promise(resolve => setTimeout(resolve, 0))

    controller = application.getControllerForElementAndIdentifier(
      document.getElementById('topics'), 'comments--topics'
    )
    controller.creativeIdValue = '42'
    controller._renderedCreativeId = '42'
    document.body.dataset.currentUserId = '7'
    controller.reloadTopicSelection.remember('3')
    controller._topicScrollInterrupted = true
    controller.debounceSaveLastTopic = jest.fn()
    reloadPickAtSave = null
    saveLastTopic.mockImplementation(async () => {
      reloadPickAtSave = controller.reloadTopicSelection.read()
      return true
    })
    interruptionStatesAtLoad = []
    controller.loadTopics = jest.fn(async () => {
      interruptionStatesAtLoad.push(controller._topicScrollInterrupted)
    })
    controller.dispatch = jest.fn()
  })

  afterEach(() => {
    application.stop()
    document.head.innerHTML = ''
    document.body.innerHTML = ''
    delete document.body.dataset.currentUserId
    sessionStorage.clear()
    jest.clearAllMocks()
    delete global.fetch
  })

  test('allows the new topic to scroll into view after name entry', async () => {
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ id: 9, name: 'New topic' }),
    })

    await controller.createTopic('New topic')

    expect(reloadPickAtSave).toEqual({ creativeId: '42', topicId: '9' })
    expect(controller.reloadTopicSelection.read()).toBeNull()
    expect(controller.loadTopics).toHaveBeenCalledTimes(1)
    expect(interruptionStatesAtLoad).toEqual([false])
  })

  test('allows the new topic to scroll into view after moving comments', async () => {
    createTopicWithComments.mockResolvedValue({
      ok: true,
      topic: { id: 10, name: 'Moved comments' },
    })

    await controller.createTopicAndMoveComments(['comment-1'], 'Moved comments')

    expect(reloadPickAtSave).toEqual({ creativeId: '42', topicId: '10' })
    expect(controller.reloadTopicSelection.read()).toBeNull()
    expect(controller.loadTopics).toHaveBeenCalledTimes(1)
    expect(interruptionStatesAtLoad).toEqual([false])
  })

  test('allows the new topic to scroll into view after an agent drop', async () => {
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ id: 11, name: 'Talk to Reviewer' }),
    })

    await controller.createTopicWithAgent({ id: 5, name: 'Reviewer' })

    expect(reloadPickAtSave).toEqual({ creativeId: '42', topicId: '11' })
    expect(controller.reloadTopicSelection.read()).toBeNull()
    expect(controller.loadTopics).toHaveBeenCalledTimes(1)
    expect(interruptionStatesAtLoad).toEqual([false])
  })
})
