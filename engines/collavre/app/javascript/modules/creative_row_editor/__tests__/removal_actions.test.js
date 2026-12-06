/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const apiQueue = { removeByDedupeKey: jest.fn() }
const creativesApi = { destroy: jest.fn(), linkExisting: jest.fn(), unconvert: jest.fn() }
const inlinePayloadFromTree = jest.fn(() => ({}))
const alertDialog = jest.fn()
const refreshRow = jest.fn()
const refreshChildren = jest.fn(() => Promise.resolve())
const hasNextTree = jest.fn(() => true)
const reloadCreativeTree = jest.fn()
const getControllerForElementAndIdentifier = jest.fn()

jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: apiQueue }))
jest.unstable_mockModule('../../../lib/api/creatives', () => ({ default: creativesApi }))
jest.unstable_mockModule('../../creative_inline_payload', () => ({ inlinePayloadFromTree }))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog: jest.fn() }))
jest.unstable_mockModule('../tree_refresh', () => ({ refreshRow, refreshChildren, hasNextTree, reloadCreativeTree }))

// removal_actions captures window.Stimulus when it is imported.
window.Stimulus = { getControllerForElementAndIdentifier }

const { deleteCurrent, bindRemovalActions, bindLinkActions } = await import('../removal_actions')

const flushPromises = () => new Promise((resolve) => setTimeout(resolve, 0))

function buildRow(id, { container = document.getElementById('creatives'), parentId = '' } = {}) {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('creative-id', String(id))
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  tree.id = `creative-${id}`
  tree.dataset.id = String(id)
  tree.dataset.parentId = parentId
  row.appendChild(tree)
  container.appendChild(row)
  return { row, tree }
}

function buildChildren(id) {
  const children = document.createElement('div')
  children.className = 'creative-children'
  children.id = `creative-children-${id}`
  document.querySelector(`creative-tree-row[creative-id="${id}"]`).after(children)
  return children
}

function button(dataset = {}) {
  const el = document.createElement('button')
  Object.assign(el.dataset, dataset)
  return el
}

function makeSession(currentTree, overrides = {}) {
  const form = document.createElement('form')
  form.dataset.creativeId = currentTree?.dataset.id || ''
  const parentInput = document.createElement('input')
  parentInput.value = currentTree?.dataset.parentId || ''
  return {
    form,
    parentInput,
    currentTree,
    isDirty: true,
    pendingSave: true,
    destroyedCreativeIds: new Set(),
    move: jest.fn(),
    closeEditor: jest.fn(),
    confirmForCurrent: jest.fn(() => Promise.resolve(true)),
    saveForm: jest.fn(() => Promise.resolve({ ok: true })),
    editTickets: { take: jest.fn() },
    ...overrides,
  }
}

function destroyResponse(ids = '') {
  return { headers: { get: () => ids } }
}

let destroyedEvents
function recordDestroyed(event) { destroyedEvents.push(event.detail) }

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div>'
  jest.clearAllMocks()
  inlinePayloadFromTree.mockImplementation(() => ({}))
  hasNextTree.mockImplementation(() => true)
  refreshChildren.mockImplementation(() => Promise.resolve())
  creativesApi.destroy.mockResolvedValue(destroyResponse())
  destroyedEvents = []
  document.addEventListener('creative-destroyed', recordDestroyed)
})

afterEach(() => {
  document.removeEventListener('creative-destroyed', recordDestroyed)
})

describe('bindRemovalActions', () => {
  test('each button confirms with its own message and deletes with or without children', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, {
      deleteBtn: button({ confirm: 'Delete?' }),
      deleteWithChildrenBtn: button({ confirm: 'Delete all?' }),
      unlinkBtn: button({ confirm: 'Unlink?' }),
    })
    bindRemovalActions(session)

    session.deleteWithChildrenBtn.click()
    await flushPromises()
    expect(session.confirmForCurrent).toHaveBeenCalledWith('Delete all?', { danger: true })
    expect(creativesApi.destroy).toHaveBeenCalledWith('1', true)
  })

  test('the plain delete and unlink buttons keep the children', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, { deleteBtn: button({ confirm: 'Delete?' }), unlinkBtn: button() })
    bindRemovalActions(session)
    session.deleteBtn.click()
    await flushPromises()
    session.unlinkBtn.click()
    await flushPromises()
    expect(creativesApi.destroy.mock.calls).toEqual([['1', false], ['1', false]])
  })

  test('a cancelled confirmation deletes nothing', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, { deleteBtn: button(), confirmForCurrent: jest.fn(() => Promise.resolve(false)) })
    bindRemovalActions(session)
    session.deleteBtn.click()
    await flushPromises()
    expect(creativesApi.destroy).not.toHaveBeenCalled()
  })
})

describe('deleteCurrent', () => {
  test('does nothing without an open persisted creative', () => {
    deleteCurrent(makeSession(null), false)
    const { tree } = buildRow(1)
    const session = makeSession(tree)
    session.form.dataset.creativeId = ''
    deleteCurrent(session, false)
    expect(creativesApi.destroy).not.toHaveBeenCalled()
  })

  test('marks the creative destroyed, drops its queued saves and moves to the next row', async () => {
    const { tree, row } = buildRow(1)
    buildRow(2)
    const session = makeSession(tree)
    deleteCurrent(session, false)
    expect(session.destroyedCreativeIds.has('1')).toBe(true)
    expect(apiQueue.removeByDedupeKey).toHaveBeenCalledWith('creative_1')
    await flushPromises()

    expect(destroyedEvents).toEqual([{ creativeIds: ['1'], removesSubtree: false }])
    expect(session.isDirty).toBe(false)
    expect(session.pendingSave).toBeNull()
    expect(hasNextTree).toHaveBeenCalledWith(tree)
    expect(session.move).toHaveBeenCalledWith(1)
    expect(session.closeEditor).not.toHaveBeenCalled()
    expect(row.isConnected).toBe(false)
    expect(reloadCreativeTree).not.toHaveBeenCalled()
  })

  test('closes the editor when the deleted row was the last one', async () => {
    const { tree } = buildRow(1)
    hasNextTree.mockReturnValue(false)
    const session = makeSession(tree)
    deleteCurrent(session, true)
    await flushPromises()
    expect(session.closeEditor).toHaveBeenCalled()
    expect(session.move).not.toHaveBeenCalled()
  })

  test('removing a link shell never deletes children', async () => {
    const { tree } = buildRow(1)
    inlinePayloadFromTree.mockReturnValue({ origin_id: 99 })
    deleteCurrent(makeSession(tree), true)
    expect(creativesApi.destroy).toHaveBeenCalledWith('1', false)
  })

  test('refetches the parent after deleting only a child that has children of its own', async () => {
    buildRow(10)
    const parentChildren = buildChildren('10')
    const { tree } = buildRow(11, { container: parentChildren, parentId: '10' })
    const ownChildren = buildChildren('11')
    buildRow(12, { container: ownChildren, parentId: '11' })
    deleteCurrent(makeSession(tree), false)
    await flushPromises()

    const parentTree = document.getElementById('creative-10')
    expect(refreshChildren).toHaveBeenCalledWith(parentTree)
    expect(refreshRow).toHaveBeenCalledWith(parentTree)
    // Promoted children come back with the refetch; the container is not dropped here.
    expect(ownChildren.isConnected).toBe(true)
    expect(reloadCreativeTree).not.toHaveBeenCalled()
  })

  test('drops the children container and reloads the root when a top-level row promotes children', async () => {
    const { tree } = buildRow(1)
    const children = buildChildren('1')
    buildRow(2, { container: children, parentId: '1' })
    deleteCurrent(makeSession(tree), false)
    await flushPromises()
    expect(children.isConnected).toBe(false)
    expect(refreshChildren).not.toHaveBeenCalled()
    expect(reloadCreativeTree).toHaveBeenCalledTimes(1)
  })

  test('reloads the root for a collapsed top-level row flagged as having children', async () => {
    const { tree, row } = buildRow(1)
    row.hasChildren = true
    deleteCurrent(makeSession(tree), false)
    await flushPromises()
    expect(reloadCreativeTree).toHaveBeenCalledTimes(1)
  })

  test('announces the server-confirmed subtree of a recursive delete', async () => {
    const { tree } = buildRow(1)
    creativesApi.destroy.mockResolvedValue(destroyResponse('1,2,3'))
    deleteCurrent(makeSession(tree), true)
    await flushPromises()
    expect(destroyedEvents).toEqual([{ creativeIds: ['1', '2', '3'], removesSubtree: true }])
    expect(reloadCreativeTree).not.toHaveBeenCalled()
  })
})

describe('bindLinkActions: link existing', () => {
  test('binding without buttons is a no-op', () => {
    expect(() => bindLinkActions(makeSession(null))).not.toThrow()
  })

  test('does nothing without an open persisted creative', () => {
    const session = makeSession(null, { linkBtn: button() })
    bindLinkActions(session)
    session.linkBtn.click()
    expect(session.editTickets.take).not.toHaveBeenCalled()
  })

  test('claims the edit ticket even when no picker controller is mounted', () => {
    const { tree } = buildRow(1)
    getControllerForElementAndIdentifier.mockReturnValue(null)
    const session = makeSession(tree, { linkBtn: button() })
    bindLinkActions(session)
    session.linkBtn.click()
    expect(session.editTickets.take).toHaveBeenCalled()
    expect(getControllerForElementAndIdentifier).toHaveBeenCalledWith(null, 'link-creative')
  })

  test('links the picked creative to the row the picker was opened on', async () => {
    const { tree } = buildRow(1)
    const modal = document.createElement('div')
    modal.id = 'link-creative-modal'
    document.body.appendChild(modal)
    const controller = { open: jest.fn() }
    getControllerForElementAndIdentifier.mockReturnValue(controller)
    creativesApi.linkExisting.mockResolvedValue({ ok: true })
    const session = makeSession(tree, { linkBtn: button() })
    bindLinkActions(session)
    session.linkBtn.click()

    expect(getControllerForElementAndIdentifier).toHaveBeenCalledWith(modal, 'link-creative')
    const [rect, onPick] = controller.open.mock.calls[0]
    expect(rect).toEqual(session.linkBtn.getBoundingClientRect())

    // The editor moved on before the pick: the link still goes to row 1.
    session.form.dataset.creativeId = '2'
    session.currentTree = null
    onPick({ id: 42 })
    await flushPromises()
    expect(creativesApi.linkExisting).toHaveBeenCalledWith('1', 42)
    expect(refreshChildren).toHaveBeenCalledWith(tree)
    expect(refreshRow).toHaveBeenCalledWith(tree)
  })
})

describe('bindLinkActions: unconvert', () => {
  // jsdom's location.reload() cannot be stubbed; it reports itself through
  // the virtual console as an unimplemented navigation instead.
  let consoleError

  beforeEach(() => {
    consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
  })

  afterEach(() => {
    consoleError.mockRestore()
  })

  function reloadAttempted() {
    return consoleError.mock.calls.some((args) => String(args[0]?.message || args[0]).includes('navigation'))
  }

  function unconvertSession(dataset = {}, overrides = {}) {
    buildRow(2)
    const { tree } = buildRow(1, { parentId: '2' })
    const session = makeSession(tree, { unconvertBtn: button(dataset), ...overrides })
    bindLinkActions(session)
    return session
  }

  async function clickUnconvert(session) {
    session.unconvertBtn.click()
    await flushPromises()
    await flushPromises()
  }

  test('does nothing without an open creative', async () => {
    const session = unconvertSession()
    session.form.dataset.creativeId = ''
    await clickUnconvert(session)
    expect(session.saveForm).not.toHaveBeenCalled()
  })

  test('does nothing when the confirmation is cancelled', async () => {
    const session = unconvertSession({ confirm: 'Unconvert?' }, { confirmForCurrent: jest.fn(() => Promise.resolve(false)) })
    await clickUnconvert(session)
    expect(session.confirmForCurrent).toHaveBeenCalledWith('Unconvert?')
    expect(session.saveForm).not.toHaveBeenCalled()
  })

  test('saves, unconverts and reloads the page on success', async () => {
    creativesApi.unconvert.mockResolvedValue({ ok: true })
    const session = unconvertSession({ confirm: 'Unconvert?' })
    session.unconvertBtn.click()
    await Promise.resolve()
    await Promise.resolve()
    expect(session.unconvertBtn.disabled).toBe(true)
    await flushPromises()
    expect(session.saveForm).toHaveBeenCalledWith(session.currentTree, '2')
    expect(creativesApi.unconvert).toHaveBeenCalledWith('1')
    expect(reloadAttempted()).toBe(true)
    expect(alertDialog).not.toHaveBeenCalled()
    expect(session.unconvertBtn.disabled).toBe(false)
  })

  test('reports the save error from the server and skips the unconvert', async () => {
    const saveResponse = { ok: false, json: () => Promise.resolve({ error: 'Rejected' }) }
    const session = unconvertSession({ error: 'Could not unconvert' }, { saveForm: jest.fn(() => Promise.resolve(saveResponse)) })
    await clickUnconvert(session)
    expect(alertDialog).toHaveBeenCalledTimes(1)
    expect(alertDialog).toHaveBeenCalledWith('Rejected')
    expect(creativesApi.unconvert).not.toHaveBeenCalled()
    expect(session.unconvertBtn.disabled).toBe(false)
  })

  test('falls back to the localized message when the error body is unreadable', async () => {
    const saveResponse = { ok: false, json: () => Promise.reject(new Error('not json')) }
    const session = unconvertSession({ error: 'Could not unconvert' }, { saveForm: jest.fn(() => Promise.resolve(saveResponse)) })
    await clickUnconvert(session)
    expect(alertDialog).toHaveBeenCalledTimes(1)
    expect(alertDialog).toHaveBeenCalledWith('Could not unconvert')
  })

  test('reports a failed unconvert response', async () => {
    creativesApi.unconvert.mockResolvedValue({ ok: false, json: () => Promise.resolve({}) })
    const session = unconvertSession()
    await clickUnconvert(session)
    expect(alertDialog).toHaveBeenCalledWith('Failed to unconvert.')
    expect(reloadAttempted()).toBe(false)
  })

  test('reports a rejected save with the generic message', async () => {
    const session = unconvertSession({ error: 'Could not unconvert' }, { saveForm: jest.fn(() => Promise.reject(new Error('offline'))) })
    await clickUnconvert(session)
    expect(alertDialog).toHaveBeenCalledWith('Could not unconvert')
    expect(session.unconvertBtn.disabled).toBe(false)
  })
})
