/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const csrfFetch = jest.fn()
jest.unstable_mockModule('../../../lib/api/csrf_fetch', () => ({ default: csrfFetch }))

const { Application } = await import('@hotwired/stimulus')
const { default: LoopRunChipController } = await import('../loop_run_chip_controller')

const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms))

const LABELS = JSON.stringify({
  states: { running: 'Running', paused: 'Paused' },
  stop_confirm: 'Stop it?',
  control_failed: 'Failed.'
})

const FIXTURE = `
  <div id="comments-popup" data-controller="comments--loop-run-chip" data-creative-id="7">
    <div class="loop-run-chip" hidden data-comments--loop-run-chip-target="chip" data-automation-labels='${LABELS}'>
      <span data-comments--loop-run-chip-target="status"></span>
      <span data-comments--loop-run-chip-target="detail"></span>
      ${['pause', 'resume', 'restart', 'stop'].map((action) => `
        <button type="button" hidden data-comments--loop-run-chip-target="action" data-loop-action="${action}"
                data-action="click->comments--loop-run-chip#control">${action}</button>`).join('')}
    </div>
  </div>
  <creative-tree-row creative-id="7"></creative-tree-row>`

const RUNNING = {
  state: 'running', iteration: 3, max: 10, source: 'rule', agent_name: 'Claude',
  creative_id: 9, topic_id: 11, creative_title: 'Login bug', rule_title: 'Auto handle', actions: ['pause', 'stop']
}

const jsonResponse = (body, ok = true) => ({ ok, json: async () => body })

describe('comments--loop-run-chip', () => {
  let application
  let popup

  const chip = () => popup.querySelector('.loop-run-chip')
  const status = () => popup.querySelector('[data-comments--loop-run-chip-target="status"]')
  const detail = () => popup.querySelector('[data-comments--loop-run-chip-target="detail"]')
  const button = (action) => popup.querySelector(`[data-loop-action="${action}"]`)
  const controller = () => application.getControllerForElementAndIdentifier(popup, 'comments--loop-run-chip')
  const switchTopic = async (topicId, mainTopicId = null) => {
    popup.dispatchEvent(new CustomEvent('comments--topics:change', { detail: { topicId, mainTopicId } }))
    await tick()
  }

  beforeEach(async () => {
    document.body.innerHTML = FIXTURE
    popup = document.getElementById('comments-popup')
    global.fetch = jest.fn(async () => jsonResponse({ loop: RUNNING, automation: { rule_count: 0, loop: RUNNING } }))
    csrfFetch.mockReset()
    csrfFetch.mockResolvedValue(jsonResponse({}))
    window.confirm = jest.fn(() => true)
    window.alert = jest.fn()
    application = Application.start()
    application.register('comments--loop-run-chip', LoopRunChipController)
    await tick()
  })

  afterEach(async () => {
    // Removing the popup disconnects the controller (stop() alone does not).
    document.body.innerHTML = ''
    await tick()
    application.stop()
    delete global.fetch
  })

  test('shows the selected topic loop with the controls it allows', async () => {
    await switchTopic('11')

    expect(global.fetch).toHaveBeenCalledWith('/creatives/7/loop_run?topic_id=11', expect.objectContaining({ cache: 'no-store' }))
    expect(chip().hidden).toBe(false)
    expect(chip().dataset.state).toBe('running')
    expect(status().textContent).toBe('🔄 3/10 · @Claude')
    expect(status().title).toBe('Running')
    expect(detail().textContent).toBe('Login bug · ⚡ Auto handle')
    expect(['pause', 'resume', 'restart', 'stop'].map((action) => button(action).hidden)).toEqual([false, true, true, false])
    expect(JSON.parse(document.querySelector('creative-tree-row').dataset.automation).loop.state).toBe('running')
  })

  test('the all-messages view reads Main, and a loop without agent or rule shows less', async () => {
    global.fetch.mockResolvedValueOnce(jsonResponse({
      loop: { ...RUNNING, state: 'paused', agent_name: null, rule_title: null, actions: undefined }
    }))
    await switchTopic('', '5')

    expect(global.fetch.mock.calls[0][0]).toBe('/creatives/7/loop_run?topic_id=5')
    expect(status().textContent).toBe('⏸ 3/10')
    expect(detail().textContent).toBe('Login bug')
    expect(popup.querySelectorAll('[data-loop-action]:not([hidden])')).toHaveLength(0)
  })

  test('hides the chip without a loop, a topic or a creative', async () => {
    global.fetch.mockResolvedValueOnce(jsonResponse({ loop: null, automation: null }))
    await switchTopic('11')
    expect(chip().hidden).toBe(true)

    await switchTopic('', null)
    expect(chip().hidden).toBe(true)

    delete popup.dataset.creativeId
    await switchTopic('11')
    expect(global.fetch).toHaveBeenCalledTimes(1)
  })

  test('a failed read hides the chip and leaves rows alone', async () => {
    global.fetch.mockResolvedValueOnce(jsonResponse({}, false))
    await switchTopic('11')

    expect(chip().hidden).toBe(true)
    expect(document.querySelector('creative-tree-row').dataset.automation).toBeUndefined()
  })

  test('logs network errors', async () => {
    const error = jest.spyOn(console, 'error').mockImplementation(() => {})
    global.fetch.mockRejectedValueOnce(new Error('offline'))
    await switchTopic('11')

    expect(error).toHaveBeenCalledWith('Failed to load loop run', expect.any(Error))
    error.mockRestore()
  })

  test('drops a response superseded by a newer topic', async () => {
    let resolveFirst
    global.fetch.mockImplementationOnce(() => new Promise((resolve) => { resolveFirst = resolve }))
    popup.dispatchEvent(new CustomEvent('comments--topics:change', { detail: { topicId: '11' } }))
    global.fetch.mockResolvedValueOnce(jsonResponse({ loop: null }))
    await switchTopic('12')
    resolveFirst(jsonResponse({ loop: RUNNING }))
    await tick()

    expect(chip().hidden).toBe(true)
  })

  test('controls the run through its creative and refreshes', async () => {
    await switchTopic('11')
    button('pause').click()
    await tick()

    expect(csrfFetch).toHaveBeenCalledWith('/creatives/9/trigger_action', expect.objectContaining({
      method: 'PATCH',
      body: JSON.stringify({ action_name: 'pause', topic_id: 11 })
    }))
    expect(global.fetch).toHaveBeenCalledTimes(2)
  })

  test('stop asks first', async () => {
    await switchTopic('11')
    window.confirm.mockReturnValueOnce(false)
    button('stop').click()
    await tick()
    expect(window.confirm).toHaveBeenCalledWith('Stop it?')
    expect(csrfFetch).not.toHaveBeenCalled()

    button('stop').click()
    await tick()
    expect(csrfFetch).toHaveBeenCalledTimes(1)
  })

  test('reports refused controls and request failures', async () => {
    await switchTopic('11')
    csrfFetch.mockResolvedValueOnce(jsonResponse({ error: 'No permission' }, false))
    button('pause').click()
    await tick()
    expect(window.alert).toHaveBeenCalledWith('No permission')

    csrfFetch.mockResolvedValueOnce({ ok: false, json: async () => { throw new Error('html') } })
    button('pause').click()
    await tick()
    expect(window.alert).toHaveBeenLastCalledWith('Failed.')

    const error = jest.spyOn(console, 'error').mockImplementation(() => {})
    csrfFetch.mockRejectedValueOnce(new Error('offline'))
    button('pause').click()
    await tick()
    expect(error).toHaveBeenCalledWith('Failed to pause loop', expect.any(Error))
    error.mockRestore()
  })

  test('ignores clicks without a loop or an action', async () => {
    await controller().control({ currentTarget: button('pause') })
    controller().loop = RUNNING
    await controller().control({ currentTarget: document.createElement('button') })
    expect(csrfFetch).not.toHaveBeenCalled()
  })

  test('falls back to English labels', async () => {
    chip().removeAttribute('data-automation-labels')
    await switchTopic('11')
    window.confirm.mockReturnValueOnce(false)
    button('stop').click()
    await tick()
    expect(window.confirm).toHaveBeenCalledWith('Stop this loop?')

    csrfFetch.mockResolvedValueOnce(jsonResponse({}, false))
    button('pause').click()
    await tick()
    expect(window.alert).toHaveBeenCalledWith('Could not update the loop.')
  })

  test('refreshes when the popup creative or the run creative is re-broadcast', async () => {
    const broadcast = async (detail) => {
      document.dispatchEvent(new CustomEvent('creative:updated', { detail }))
      await tick()
    }
    await broadcast({ creativeId: 7 })
    expect(global.fetch).not.toHaveBeenCalled()

    await switchTopic('11')
    await broadcast({ creativeId: 3, originId: 9 })
    await broadcast({ creativeId: 7 })
    await broadcast({ creativeId: 4 })
    await broadcast(undefined)
    expect(global.fetch).toHaveBeenCalledTimes(3)
  })

  test('a linked chat refreshes when its origin is re-broadcast before any loop exists', async () => {
    popup.dataset.effectiveCreativeId = '9'
    global.fetch.mockResolvedValueOnce(jsonResponse({ loop: null }))
    await switchTopic('11')
    expect(chip().hidden).toBe(true)

    document.dispatchEvent(new CustomEvent('creative:updated', { detail: { creativeId: 9, originId: null } }))
    await tick()

    expect(global.fetch).toHaveBeenCalledTimes(2)
    expect(chip().hidden).toBe(false)
  })

  test('switching topics drops the previous run before the new one loads', async () => {
    await switchTopic('11')
    global.fetch.mockImplementationOnce(() => new Promise(() => {}))
    popup.dispatchEvent(new CustomEvent('comments--topics:change', { detail: { topicId: '12' } }))

    expect(chip().hidden).toBe(true)
    button('pause').click()
    await tick()
    expect(csrfFetch).not.toHaveBeenCalled()
  })

  test('the same topic announced again keeps its run on screen while it refreshes', async () => {
    await switchTopic('11')
    let finishLoad
    global.fetch.mockImplementationOnce(() => new Promise((resolve) => { finishLoad = resolve }))
    popup.dispatchEvent(new CustomEvent('comments--topics:change', { detail: { topicId: '11' } }))

    expect(chip().hidden).toBe(false)
    expect(global.fetch).toHaveBeenCalledTimes(2)
    finishLoad(jsonResponse({ loop: { ...RUNNING, iteration: 4 } }))
    await tick()
    expect(chip().hidden).toBe(false)
    expect(status().textContent).toBe('🔄 4/10 · @Claude')
  })

  test('the all-messages view and its Main topic are the same topic', async () => {
    await switchTopic('', '5')
    global.fetch.mockImplementationOnce(() => new Promise(() => {}))
    popup.dispatchEvent(new CustomEvent('comments--topics:change', { detail: { topicId: '5' } }))

    expect(chip().hidden).toBe(false)
  })

  test('the same topic id read for another creative drops the shown run', async () => {
    await switchTopic('11')
    controller().creativeIdShown = '8'
    global.fetch.mockImplementationOnce(() => new Promise(() => {}))
    popup.dispatchEvent(new CustomEvent('comments--topics:change', { detail: { topicId: '11' } }))

    expect(chip().hidden).toBe(true)
  })

  test('opening a different chat drops the previous run and its pending load', async () => {
    await switchTopic('11')
    let finishLoad
    global.fetch.mockImplementationOnce(() => new Promise((resolve) => { finishLoad = resolve }))
    controller().creativeUpdated({ creativeId: 7 })

    popup.dataset.creativeId = '8'
    await Promise.resolve()

    expect(chip().hidden).toBe(true)
    expect(controller().topicId).toBeNull()
    button('pause').click()
    finishLoad(jsonResponse({ loop: RUNNING }))
    await tick()
    expect(csrfFetch).not.toHaveBeenCalled()
    expect(chip().hidden).toBe(true)
  })

  test('reopening the same chat keeps its run', async () => {
    await switchTopic('11')
    popup.dataset.creativeId = '7'
    await Promise.resolve()

    expect(chip().hidden).toBe(false)
    expect(controller().topicId).toBe('11')
  })

  test('a saved context change refreshes the requester badge', async () => {
    await switchTopic('11')
    global.fetch.mockClear()
    const automation = { rule_count: 2, loop: null }
    global.fetch.mockResolvedValueOnce(jsonResponse({ loop: null, automation }))
    popup.dispatchEvent(new CustomEvent('comments--contexts:changed', { detail: { creativeId: '7' } }))
    await tick()

    expect(global.fetch).toHaveBeenCalledWith('/creatives/7/loop_run?topic_id=11', expect.anything())
    expect(chip().hidden).toBe(true)
    expect(JSON.parse(document.querySelector('creative-tree-row').dataset.automation).rule_count).toBe(2)
  })

  test('a loop action from the header loop status button refreshes the chip; its own actions announce themselves', async () => {
    await switchTopic('11')
    const announced = []
    popup.addEventListener('collavre:loop-changed', (event) => announced.push(event.detail))
    global.fetch.mockClear()

    popup.dispatchEvent(new CustomEvent('collavre:loop-changed', { detail: { source: 'status-button' } }))
    await tick()
    expect(global.fetch).toHaveBeenCalledTimes(1)

    button('pause').click()
    await tick()
    expect(announced).toContainEqual({ source: 'run-chip' })
    // The chip's own announcement does not trigger a second refresh of itself.
    expect(global.fetch).toHaveBeenCalledTimes(2)
  })

  test('closing the popup hides the chip', async () => {
    await switchTopic('11')
    popup.dispatchEvent(new CustomEvent('comments-popup:closed'))

    expect(chip().hidden).toBe(true)
    expect(controller().topicId).toBeNull()
  })

  test('works without a chip element', async () => {
    chip().remove()
    await switchTopic('11')
    expect(controller().labels).toEqual({})
  })

  test('topic changes without detail read nothing', async () => {
    popup.dispatchEvent(new CustomEvent('comments--topics:change'))
    await tick()
    expect(global.fetch).not.toHaveBeenCalled()
  })
})
