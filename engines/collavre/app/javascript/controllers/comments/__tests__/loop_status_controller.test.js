/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import LoopStatusController, { actionFor } from '../loop_status_controller'

const LABELS = {
  states: { running: 'Running', paused: 'Paused', completed: 'Completed' },
  actions: { pause: 'click to pause', resume: 'click to resume', restart: 'click to restart' }
}

function response(json, ok = true) {
  return { ok, json: async () => json, headers: { get: () => null } }
}

function buildController() {
  document.body.innerHTML = `
    <div id="comments-popup">
      <button data-comments--loop-status-target="button" style="display:none;">
        <svg class="trigger-zap-icon"></svg>
      </button>
    </div>`
  const controller = Object.create(LoopStatusController.prototype)
  const button = document.querySelector('button')
  Object.defineProperty(controller, 'element', { value: document.getElementById('comments-popup') })
  Object.defineProperty(controller, 'hasButtonTarget', { get: () => true })
  Object.defineProperty(controller, 'buttonTarget', { get: () => button })
  Object.defineProperty(controller, 'labelsValue', { get: () => LABELS })
  controller._reset()
  return { controller, button }
}

describe('loop status controller', () => {
  let originalFetch

  beforeEach(() => { originalFetch = global.fetch })
  afterEach(() => { global.fetch = originalFetch })

  test('maps loop states to control actions', () => {
    expect(actionFor('running')).toBe('pause')
    expect(actionFor('pending_verification')).toBe('pause')
    expect(actionFor('paused')).toBe('resume')
    expect(actionFor('stuck')).toBe('resume')
    expect(actionFor('awaiting_user')).toBe('resume')
    expect(actionFor('completed')).toBe('restart')
    expect(actionFor('max_reached')).toBe('restart')
    expect(actionFor(undefined)).toBeNull()
  })

  test('shows a running loop with its iteration and the pause hint', async () => {
    const { controller, button } = buildController()
    global.fetch = jest.fn().mockResolvedValue(response({
      can_edit: true, trigger_loop: { state: 'running', current_iteration: 2, max_iterations: 5 }
    }))

    await controller.onPopupOpened({ creativeId: '42' })

    expect(global.fetch).toHaveBeenCalledWith('/creatives/42.json', { cache: 'no-store' })
    expect(button.style.display).toBe('')
    expect(button.classList.contains('trigger-running')).toBe(true)
    expect(button.querySelector('svg').style.color).toBe('var(--color-active)')
    expect(button.title).toBe('Running (2/5) — click to pause')
  })

  test('read-only viewers see the state without an action hint', async () => {
    const { controller, button } = buildController()
    global.fetch = jest.fn().mockResolvedValue(response({ trigger_loop: { state: 'unknown' } }))

    await controller.onPopupOpened({ creativeId: '42' })

    expect(button.title).toBe('unknown (0/10)')
    expect(button.querySelector('svg').style.color).toBe('var(--text-muted)')
  })

  test('hides the button without a loop and on close', async () => {
    const { controller, button } = buildController()
    global.fetch = jest.fn().mockResolvedValue(response({ can_edit: true, trigger_loop: { state: 'paused' } }))
    await controller.onPopupOpened({ creativeId: '42' })
    expect(button.style.display).toBe('')

    controller.onPopupClosed()
    expect(button.style.display).toBe('none')
    expect(button.title).toBe('')

    global.fetch = jest.fn().mockResolvedValue(response({ can_edit: true, trigger_loop: null }))
    await controller.onPopupOpened({ creativeId: '43' })
    expect(button.style.display).toBe('none')
  })

  test('ignores failed and stale loads', async () => {
    const { controller, button } = buildController()
    const errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {})
    global.fetch = jest.fn().mockResolvedValue(response({}, false))
    await controller.onPopupOpened({ creativeId: '42' })
    expect(controller.loop).toBeNull()

    global.fetch = jest.fn().mockImplementation(async () => {
      controller._creativeId = '99'
      return response({ trigger_loop: { state: 'running' } })
    })
    controller._creativeId = '42'
    await controller._load()
    expect(controller.loop).toBeNull()

    global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
    await controller._load()
    expect(errorSpy).toHaveBeenCalledWith('Failed to load loop state', expect.any(Error))

    controller._creativeId = null
    await controller._load()
    expect(button.style.display).toBe('none')
    errorSpy.mockRestore()
  })

  test('click sends the action for the current state, announces it and reloads', async () => {
    const { controller, button } = buildController()
    const announced = []
    controller.element.addEventListener('collavre:loop-changed', (event) => announced.push(event.detail))
    controller._creativeId = '42'
    controller.canWrite = true
    controller.loop = { state: 'completed', current_iteration: 5, max_iterations: 5 }
    global.fetch = jest.fn()
      .mockResolvedValueOnce(response({}))
      .mockResolvedValueOnce(response({ can_edit: true, trigger_loop: { state: 'running' } }))

    await controller.click()

    const [ url, options ] = global.fetch.mock.calls[0]
    expect(url).toBe('/creatives/42/trigger_action')
    expect(options.method).toBe('PATCH')
    expect(JSON.parse(options.body)).toEqual({ action_name: 'restart' })
    expect(announced).toEqual([{ source: 'status-button' }])
    expect(button.title).toBe('Running (0/10) — click to pause')
  })

  test('click does nothing without permission or action, and logs failures', async () => {
    const { controller } = buildController()
    const announced = []
    controller.element.addEventListener('collavre:loop-changed', (event) => announced.push(event.detail))
    global.fetch = jest.fn()
    controller._creativeId = '42'
    controller.loop = { state: 'running' }
    await controller.click()
    controller.canWrite = true
    controller.loop = null
    await controller.click()
    expect(global.fetch).not.toHaveBeenCalled()

    const errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {})
    controller.loop = { state: 'paused' }
    global.fetch = jest.fn().mockResolvedValueOnce(response({}, false))
    await controller.click()
    expect(global.fetch).toHaveBeenCalledTimes(1)

    global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
    await controller.click()
    expect(errorSpy).toHaveBeenCalledWith('Failed to resume loop', expect.any(Error))
    expect(announced).toEqual([])
    errorSpy.mockRestore()
  })

  test('reloads on loop actions announced by other controls only', () => {
    const { controller } = buildController()
    controller._load = jest.fn()
    controller.connect()
    controller._creativeId = '42'

    controller.element.dispatchEvent(new CustomEvent('collavre:loop-changed', { detail: { source: 'run-chip' } }))
    controller.element.dispatchEvent(new CustomEvent('collavre:loop-changed', { detail: { source: 'status-button' } }))
    expect(controller._load).toHaveBeenCalledTimes(1)

    controller.disconnect()
    controller.element.dispatchEvent(new CustomEvent('collavre:loop-changed', { detail: { source: 'run-chip' } }))
    expect(controller._load).toHaveBeenCalledTimes(1)
  })

  test('reloads on creative:updated for this creative or its origin only', async () => {
    const { controller } = buildController()
    controller._load = jest.fn()
    controller.connect()
    controller._creativeId = '42'

    document.dispatchEvent(new window.CustomEvent('creative:updated', { detail: { creativeId: 7 } }))
    document.dispatchEvent(new window.CustomEvent('creative:updated', { detail: { creativeId: 42 } }))
    document.dispatchEvent(new window.CustomEvent('creative:updated', { detail: { originId: 42 } }))
    document.dispatchEvent(new window.CustomEvent('creative:updated'))
    expect(controller._load).toHaveBeenCalledTimes(2)

    controller.disconnect()
    document.dispatchEvent(new window.CustomEvent('creative:updated', { detail: { creativeId: 42 } }))
    expect(controller._load).toHaveBeenCalledTimes(2)
  })

  test('render is a no-op without a button target', () => {
    const controller = Object.create(LoopStatusController.prototype)
    Object.defineProperty(controller, 'hasButtonTarget', { get: () => false })
    expect(() => controller._render()).not.toThrow()
  })
})
