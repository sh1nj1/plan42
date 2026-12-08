/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import ContextsController from '../contexts_controller'
import { writeDragData } from '../../../lib/dnd/envelope'

let application, controller, popup
function drag(type, target, values = {}, x = 0) {
  const event = new Event(type, { bubbles: true, cancelable: true })
  Object.assign(event, { clientX: x, dataTransfer: {
    get types() { return Object.keys(values) },
    getData: type => values[type] || '', setData: (type, value) => { values[type] = value }
  } })
  target.dispatchEvent(event)
  return event
}
function creativeValues(ids) {
  const values = {}
  writeDragData({ setData: (type, value) => { values[type] = value } },
    { kind: 'creative', ids, payload: { creativeId: ids[0], treeId: 'tree' } })
  return values
}
beforeEach(async () => {
  global.requestAnimationFrame = fn => { fn(); return 0 }
  document.body.innerHTML = `<div id="comments-popup" data-controller="comments--contexts" data-creative-id="42" data-context-update-error-text="Could not update contexts">
    <button data-comments--contexts-target="toggleButton"></button>
    <div data-comments--contexts-target="bar"><div data-comments--contexts-target="list"></div></div>
    <form id="new-comment-form"></form></div>`
  popup = document.getElementById('comments-popup')
  application = Application.start()
  application.register('comments--contexts', ContextsController)
  await new Promise(resolve => setTimeout(resolve, 0))
  controller = application.getControllerForElementAndIdentifier(popup, 'comments--contexts')
  controller.canManage = true
  controller.contexts = [{ id: 10 }, { id: 20 }, { id: 99, inherited: true }]
  controller._updateContextIds = jest.fn().mockResolvedValue()
  controller.loadContexts = jest.fn().mockImplementation(async () => { controller._contextDropNeedsRefresh = false; return true })
  controller.renderContexts()
  controller._bindPopupDragDetection()
})
afterEach(() => {
  controller.disconnect()
  application.stop()
  document.body.innerHTML = ''
})

test('creative bundle is added in one command, excluding inherited and existing contexts', async () => {
  const values = creativeValues(['10', '30', '40', '99', '30'])
  const over = drag('dragover', controller.listTarget, values)
  expect(over.defaultPrevented).toBe(true)
  expect(controller.listTarget.classList.contains('dnd-over-into')).toBe(true)
  drag('drop', controller.listTarget, values)
  await Promise.resolve()
  expect(controller._updateContextIds).toHaveBeenCalledTimes(1)
  expect(controller._updateContextIds).toHaveBeenCalledWith([10, 20, 30, 40])
  expect(controller.listTarget.classList.contains('dnd-over-into')).toBe(false)
})

test('form and unauthorized drops never add contexts', () => {
  const values = creativeValues(['30'])
  drag('drop', document.querySelector('form'), values)
  controller.canManage = false
  drag('drop', controller.listTarget, values)
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})

test('context reorder saves the full arranged order, including inherited contexts', async () => {
  controller._patchContexts = jest.fn().mockResolvedValue(true)
  const values = {}
  const source = popup.querySelector('[data-context-id="10"]')
  const target = popup.querySelector('[data-context-id="20"]')
  drag('dragstart', source, values)
  expect(values['application/x-context-id']).toBe('10')
  expect(drag('dragover', source, values).defaultPrevented).toBe(false)
  drag('drop', target, values, 10)
  await Promise.resolve()
  expect(controller._patchContexts).toHaveBeenCalledWith({ context_order: [20, 10, 99] })
  expect(controller._updateContextIds).not.toHaveBeenCalled()
  drag('dragend', source, values)
  expect(source.classList.contains('context-dragging')).toBe(false)
})

test('ancestor-ordered contexts are not draggable but accept drops', async () => {
  controller._patchContexts = jest.fn().mockResolvedValue(true)
  controller.contexts = [{ id: 10 }, { id: 20, order_locked: true }, { id: 99, inherited: true, order_locked: true }]
  controller.renderContexts()
  expect(popup.querySelector('[data-context-id="10"]').getAttribute('draggable')).toBe('true')
  expect(popup.querySelector('[data-context-id="20"]').hasAttribute('draggable')).toBe(false)
  expect(popup.querySelector('[data-context-id="99"]').hasAttribute('draggable')).toBe(false)
  const values = {}
  drag('dragstart', popup.querySelector('[data-context-id="10"]'), values)
  drag('drop', popup.querySelector('[data-context-id="99"]'), values, 10)
  await Promise.resolve()
  expect(controller._patchContexts).toHaveBeenCalledWith({ context_order: [20, 99, 10] })
})

test('system contexts are neither dragged nor drop targets', async () => {
  controller._patchContexts = jest.fn().mockResolvedValue(true)
  controller.contexts = [{ id: 5, system: true, order_locked: true }, { id: 10 }]
  controller.renderContexts()
  const system = popup.querySelector('[data-context-id="5"]')
  expect(system.hasAttribute('draggable')).toBe(false)
  expect(system.dataset.system).toBe('true')
  const values = {}
  drag('dragstart', popup.querySelector('[data-context-id="10"]'), values)
  expect(drag('dragover', system, values, 0).defaultPrevented).toBe(false)
  drag('drop', system, values, 0)
  await Promise.resolve()
  expect(controller._patchContexts).not.toHaveBeenCalled()
})

test('inherited or ancestor-ordered contexts cannot be moved', async () => {
  controller._patchContexts = jest.fn().mockResolvedValue(true)
  controller.contexts = [{ id: 10 }, { id: 20, order_locked: true }, { id: 99, inherited: true }]
  const target = popup.querySelector('[data-context-id="10"]')
  await controller.handleReorderDrop({ el: target, ids: ['99'], hit: 'left' })
  await controller.handleReorderDrop({ el: target, ids: ['20'], hit: 'left' })
  expect(controller._patchContexts).not.toHaveBeenCalled()
})

test('reorder ignores unknown or self-targeted drops', async () => {
  controller._patchContexts = jest.fn().mockResolvedValue(true)
  const target = popup.querySelector('[data-context-id="10"]')
  await controller.handleReorderDrop({ el: target, ids: ['10'], hit: 'left' })
  await controller.handleReorderDrop({ el: target, ids: ['555'], hit: 'left' })
  expect(controller._patchContexts).not.toHaveBeenCalled()
})

test('leaving an empty popup restores hidden context list', () => {
  controller.contexts = []
  const values = creativeValues(['30'])
  drag('dragover', popup, values)
  expect(controller.listVisible).toBe(true)
  drag('dragleave', popup, values)
  expect(controller.listVisible).toBe(false)
})


test('rejected bundle keeps the existing view and reports the failure', async () => {
  controller._updateContextIds.mockResolvedValue(false)
  await controller._addDroppedContexts(['30', '40'])
  expect(controller.contexts.map(context => context.id)).toEqual([10, 20, 99])
  expect(controller.loadContexts).not.toHaveBeenCalled()
  expect(document.querySelector('[role="alertdialog"]').textContent).toContain('Could not update contexts')
  document.querySelector('[role="alertdialog"] button').click()
})

test('duplicate-only and invalid IDs never write', async () => {
  await controller._addDroppedContexts(['10', '99', '42', '0', '-1', '1.5', 'NaN'])
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})

test('successive bundles preserve the preceding successful additions', async () => {
  controller.loadContexts.mockImplementation(async () => {
    controller.contexts = [{ id: 10 }, { id: 20 }, { id: 30 }]
    controller._contextDropNeedsRefresh = false
    return true
  })
  const first = controller._addDroppedContexts(['30'])
  const second = controller._addDroppedContexts(['40'])
  await Promise.all([first, second])
  expect(controller._updateContextIds.mock.calls).toEqual([[[10, 20, 30]], [[10, 20, 30, 40]]])
})

test('queued bundle is cancelled when the popup switches creative', async () => {
  const pending = controller._addDroppedContexts(['30'])
  popup.dataset.creativeId = '77'
  await pending
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})


test.each([
  { ok: false, status: 403 },
  { ok: true, redirected: true },
  { ok: true, headers: { get: () => 'text/html' } },
])('context patch rejects failed or login responses: %j', async response => {
  const originalFetch = global.fetch
  global.fetch = jest.fn().mockResolvedValue(response)
  const error = jest.spyOn(console, 'error').mockImplementation(() => {})
  try {
    expect(await controller._sendContextPatch('42', { context_ids: [10, 30] })).toBe(false)
  } finally {
    global.fetch = originalFetch
    error.mockRestore()
  }
})

test('context patch requests a JSON response', async () => {
  const originalFetch = global.fetch
  global.fetch = jest.fn().mockResolvedValue({ ok: true, headers: { get: () => 'application/json' } })
  try {
    expect(await controller._sendContextPatch('42', { context_ids: [10, 30] })).toBe(true)
    expect(global.fetch).toHaveBeenCalledWith('/creatives/42/update_contexts', expect.objectContaining({
      headers: expect.objectContaining({ Accept: 'application/json' }),
    }))
  } finally {
    global.fetch = originalFetch
  }
})

test('a saved context patch offers access to the agents its rules are missing', async () => {
  const originalFetch = global.fetch
  const body = { missing_agents: [] }
  global.fetch = jest.fn().mockResolvedValue({ ok: true, headers: { get: () => 'application/json' }, json: () => Promise.resolve(body) })
  try {
    expect(await controller._sendContextPatch('42', { context_ids: [10, 30] })).toBe(true)
    await expect(controller.agentAccessPrompt).resolves.toBe(false)
  } finally {
    global.fetch = originalFetch
  }
})

test('context patch reports network uncertainty and successful writes distinctly', async () => {
  const originalFetch = global.fetch
  global.fetch = jest.fn().mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce({ ok: true })
  const error = jest.spyOn(console, 'error').mockImplementation(() => {})
  try {
    expect(await controller._sendContextPatch('42', { context_ids: [10, 30] })).toBe(false)
    expect(await controller._sendContextPatch('42', { context_ids: [10, 30] })).toBe(true)
  } finally {
    global.fetch = originalFetch
    error.mockRestore()
  }
})


test('failed reload blocks a later bundle from overwriting a successful addition', async () => {
  controller.loadContexts.mockResolvedValue(false)
  await controller._addDroppedContexts(['30'])
  document.querySelector('[role="alertdialog"] button').click()
  await controller._addDroppedContexts(['40'])
  expect(controller._updateContextIds.mock.calls).toEqual([[[10, 20, 30]]])
  document.querySelector('[role="alertdialog"] button').click()
})

test('permission revocation while a queued bundle refreshes cancels its write', async () => {
  controller._contextDropNeedsRefresh = true
  controller.loadContexts.mockImplementation(async () => {
    controller.canManage = false
    return true
  })
  await controller._addDroppedContexts(['30'])
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})

test('a popup switch during refresh cancels the queued bundle', async () => {
  controller._contextDropNeedsRefresh = true
  controller.loadContexts.mockImplementation(async () => {
    popup.dataset.creativeId = '77'
    return true
  })
  await controller._addDroppedContexts(['30'])
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})

test('a popup switch during save does not reload the new creative as the old result', async () => {
  controller._updateContextIds.mockImplementation(async () => {
    popup.dataset.creativeId = '77'
    return true
  })
  await controller._addDroppedContexts(['30'])
  expect(controller.loadContexts).not.toHaveBeenCalled()
})

test('refresh after an uncertain write preserves server additions before retrying', async () => {
  controller._contextDropNeedsRefresh = true
  controller.loadContexts.mockImplementation(async () => {
    controller.contexts = [{ id: 10 }, { id: 20 }, { id: 30 }]
    controller._contextDropNeedsRefresh = false
    return true
  })
  await controller._addDroppedContexts(['30', '40', '9007199254740992'])
  expect(controller._updateContextIds).toHaveBeenCalledWith([10, 20, 30, 40])
})

test('a failed write reports the supplied localized message', async () => {
  popup.dataset.contextUpdateErrorText = '컨텍스트를 업데이트하지 못했습니다.'
  controller._updateContextIds.mockResolvedValue(false)
  await controller._addDroppedContexts(['30'])
  expect(document.querySelector('[role="alertdialog"]').textContent).toContain('컨텍스트를 업데이트하지 못했습니다.')
  document.querySelector('[role="alertdialog"] button').click()
})

test('context drag cancelled before its animation frame does not restore stale feedback', () => {
  let frame
  global.requestAnimationFrame = fn => { frame = fn; return 0 }
  const source = popup.querySelector('[data-context-id="10"]')
  drag('dragstart', source, {})
  drag('dragend', source, {})
  frame()
  expect(source.classList.contains('context-dragging')).toBe(false)
})

test('reordering before a context keeps inherited items in the order and ignores missing IDs', async () => {
  controller._patchContexts = jest.fn().mockResolvedValue(true)
  const target = popup.querySelector('[data-context-id="10"]')
  await controller.handleReorderDrop({ el: target, ids: ['20'], hit: 'left' })
  expect(controller._patchContexts).toHaveBeenCalledWith({ context_order: [20, 10, 99] })
  controller._patchContexts.mockClear()
  for (const id of ['0', '10', '123']) {
    await controller.handleReorderDrop({ el: target, ids: [id], hit: 'left' })
  }
  expect(controller._patchContexts).not.toHaveBeenCalled()
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})

test('disconnect removes the popup drop zone and its preview', () => {
  const values = creativeValues(['30'])
  drag('dragover', controller.listTarget, values)
  controller.disconnect()
  expect(controller.listTarget.classList.contains('dnd-over-into')).toBe(false)
  expect(drag('drop', controller.listTarget, values).defaultPrevented).toBe(false)
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})

test('context bundle propagates the real PATCH outcome instead of assuming success', async () => {
  const originalFetch = global.fetch
  global.fetch = jest.fn().mockResolvedValue({ ok: true, headers: { get: () => 'application/json' } })
  controller._updateContextIds = ContextsController.prototype._updateContextIds
  try {
    await controller._addDroppedContexts(['30', '40'])
    expect(global.fetch).toHaveBeenCalledWith('/creatives/42/update_contexts', expect.objectContaining({
      method: 'PATCH', body: JSON.stringify({ context_ids: [10, 20, 30, 40] })
    }))
    expect(controller.loadContexts).toHaveBeenCalledTimes(1)
  } finally {
    global.fetch = originalFetch
  }
})
test('disconnect clears popup preview and removes delegated drop listeners', () => {
  const values = creativeValues(['30'])
  drag('dragover', controller.listTarget, values)
  expect(controller.listTarget.classList.contains('dnd-over-into')).toBe(true)
  controller.disconnect()
  expect(controller.listTarget.classList.contains('dnd-over-into')).toBe(false)
  expect(drag('dragover', controller.listTarget, values).defaultPrevented).toBe(false)
  drag('drop', controller.listTarget, values)
  expect(controller._updateContextIds).not.toHaveBeenCalled()
})



describe('serialized context writes against a fake server', () => {
  let serverIds, serverOrder, pendingPatches, pendingLoads, originalFetch, errorSpy

  const flush = () => new Promise(resolve => setTimeout(resolve, 0))
  const contextsBody = () => ({ ok: true, json: async () => ({
    contexts: [...serverIds.map(id => ({ id })), { id: 99, inherited: true }], can_manage: true
  }) })
  const patchOk = () => ({ ok: true, headers: { get: () => 'application/json' } })
  const removalEvent = id => ({ stopPropagation() {}, currentTarget: { dataset: { contextId: String(id) } } })

  beforeEach(() => {
    serverIds = [10, 20]
    serverOrder = null
    pendingPatches = []
    pendingLoads = []
    originalFetch = global.fetch
    errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {})
    delete controller.loadContexts
    delete controller._updateContextIds
    global.fetch = jest.fn((url, options) => {
      if (options?.method === 'PATCH') {
        const { context_ids: ids, context_order: order } = JSON.parse(options.body)
        return new Promise(resolve => pendingPatches.push(() => {
          if (ids) serverIds = ids
          if (order) serverOrder = order
          resolve(patchOk())
        }))
      }
      return new Promise(resolve => pendingLoads.push(resolve))
    })
  })

  afterEach(() => {
    global.fetch = originalFetch
    errorSpy.mockRestore()
    document.querySelectorAll('[role="alertdialog"] button').forEach(button => button.click())
  })

  const settle = async () => {
    for (let i = 0; i < 12; i += 1) {
      pendingPatches.splice(0).forEach(release => release())
      pendingLoads.splice(0).forEach(resolve => resolve(contextsBody()))
      await flush()
    }
  }

  test.each(['disconnect', 'reopen'])('queued writes expire after %s even when creative ID is unchanged', async (transition) => {
    const first = controller._addDroppedContexts(['30'])
    await flush()
    const queued = controller._addContextId('40')
    if (transition === 'disconnect') controller.disconnect()
    else {
      controller.onChatWillOpen({ creativeId: '77' })
      controller.onChatWillOpen({ creativeId: '42' })
      controller.contexts = [{ id: 10 }, { id: 20 }]
      controller.canManage = true
    }
    await settle()
    await Promise.all([first, queued])
    expect(serverIds).toEqual([10, 20, 30])
    expect(global.fetch.mock.calls.filter(([, options]) => options?.method === 'PATCH')).toHaveLength(1)
    expect(pendingLoads).toHaveLength(0)
  })

  test('old completion cannot dirty refresh state after reconnect and a fresh addition succeeds', async () => {
    const first = controller._addDroppedContexts(['30'])
    await flush()
    controller.disconnect()
    controller.connect()
    controller.canManage = true
    controller.contexts = [{ id: 10 }, { id: 20 }, { id: 30 }]
    pendingPatches.splice(0).forEach(release => release())
    await first
    expect(controller._contextDropNeedsRefresh).toBe(false)
    const added = controller._addContextId('40')
    await flush()
    expect(pendingLoads).toHaveLength(0)
    expect(pendingPatches).toHaveLength(1)
    await settle()
    await added
    expect(serverIds).toEqual([10, 20, 30, 40])
  })

  test('a whole-list patch waiting behind another PATCH expires before transmission', async () => {
    const disabled = controller._patchContexts({ disabled_context_ids: [10] })
    await flush()
    const drop = controller._addDroppedContexts(['30'])
    await flush()
    controller.disconnect()
    await settle()
    await Promise.all([disabled, drop])
    expect(global.fetch.mock.calls.filter(([, options]) => options?.method === 'PATCH')).toHaveLength(1)
    expect(serverIds).toEqual([10, 20])
  })

  test('removing a missing or invalid context never writes the whole list', async () => {
    await controller.removeContext(removalEvent(0))
    await controller.removeContext(removalEvent(777))
    expect(global.fetch).not.toHaveBeenCalled()
  })

  test('a removal clicked while a bundle write is in flight keeps both outcomes', async () => {
    const drop = controller._addDroppedContexts(['30', '40'])
    await flush()
    expect(pendingPatches.length).toBe(1)
    const removal = controller.removeContext(removalEvent(10))
    await settle()
    await Promise.all([drop, removal])
    expect(serverIds).toEqual([20, 30, 40])
    expect(controller.contexts.filter(context => !context.inherited).map(context => context.id)).toEqual([20, 30, 40])
  })

  test('a reorder queued behind a bundle write reorders the reloaded list', async () => {
    const drop = controller._addDroppedContexts(['30'])
    await flush()
    const reorder = controller.handleReorderDrop({ el: popup.querySelector('[data-context-id="10"]'), ids: ['20'], hit: 'left' })
    await settle()
    await Promise.all([drop, reorder])
    expect(serverIds).toEqual([10, 20, 30])
    expect(serverOrder).toEqual([20, 10, 30, 99])
  })

  test('a bundle dropped after a failed reload does not resurrect a removed context', async () => {
    const removal = controller.removeContext(removalEvent(10))
    await flush()
    pendingPatches.splice(0).forEach(release => release())
    await flush()
    pendingLoads.splice(0).forEach(resolve => resolve({ ok: false }))
    await removal
    document.querySelectorAll('[role="alertdialog"] button').forEach(button => button.click())
    const drop = controller._addDroppedContexts(['40'])
    await settle()
    await drop
    expect(serverIds).toEqual([20, 40])
  })

  test('a modal addition queued behind a bundle write keeps the bundle', async () => {
    const drop = controller._addDroppedContexts(['30'])
    await flush()
    const added = controller._addContextId('40')
    await settle()
    await Promise.all([drop, added])
    expect(serverIds).toEqual([10, 20, 30, 40])
  })

  test('a modal addition of an existing or invalid creative never writes', async () => {
    for (const id of [10, '99', 42, 0, -3, 1.5, 'nope', Number.MAX_SAFE_INTEGER + 1]) {
      await controller._addContextId(id)
      await settle()
    }
    expect(global.fetch).not.toHaveBeenCalledWith('/creatives/42/update_contexts', expect.anything())
    expect(serverIds).toEqual([10, 20])
  })

  test('a reload superseded by a concurrent load is not reported as a failed write', async () => {
    const drop = controller._addDroppedContexts(['30'])
    await flush()
    pendingPatches.splice(0).forEach(release => release())
    await flush()
    expect(pendingLoads.length).toBe(1)
    const competing = controller.loadContexts()
    expect(pendingLoads.length).toBe(2)
    await settle()
    await Promise.all([drop, competing])
    expect(serverIds).toEqual([10, 20, 30])
    expect(document.querySelector('[role="alertdialog"]')).toBeNull()
  })
})
