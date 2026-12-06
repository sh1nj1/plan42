/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

const alertDialog = jest.fn()
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog: jest.fn() }))

const { default: ListController } = await import('../list_controller')

function buildController() {
  document.head.innerHTML = '<meta name="csrf-token" content="token">'
  const element = document.createElement('div')
  element.dataset.actionUpdateErrorText = 'Translated update error'
  element.dataset.moveErrorText = 'Translated move error'
  document.body.appendChild(element)

  const controller = Object.create(ListController.prototype)
  Object.defineProperty(controller, 'element', { value: element })
  controller.creativeId = 7
  controller.topicQueryString = () => ''
  return controller
}

describe('list_controller translated error text', () => {
  let consoleError

  beforeEach(() => {
    consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
  })

  afterEach(() => {
    document.body.innerHTML = ''
    consoleError.mockRestore()
    jest.clearAllMocks()
    delete global.fetch
  })

  test('uses the translated text when an action update fails', async () => {
    global.fetch = jest.fn(async () => ({ ok: false }))
    const controller = buildController()
    const form = document.createElement('form')
    form.setAttribute('data-comment-id', '3')
    form.innerHTML = '<textarea class="comment-action-edit-textarea">x</textarea>'

    controller.updateCommentAction(form)
    await new Promise((resolve) => setTimeout(resolve, 0))

    expect(alertDialog).toHaveBeenCalledWith('Translated update error')
  })

  test('uses the translated text when moving comments fails without a server message', async () => {
    global.fetch = jest.fn(async () => ({ ok: false, json: async () => ({}) }))
    const controller = buildController()

    await controller.handleMoveToTopic({ detail: { commentIds: [ '1' ], targetTopicId: '2' } })

    expect(alertDialog).toHaveBeenCalledWith('Translated move error')
  })

  test('uses the translated text when the move request throws', async () => {
    global.fetch = jest.fn(async () => { throw new Error('offline') })
    const controller = buildController()

    await controller.handleMoveToTopic({ detail: { commentIds: [ '1' ], targetTopicId: '2' } })

    expect(alertDialog).toHaveBeenCalledWith('Translated move error')
  })
})
