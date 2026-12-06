/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const apiQueue = { waitFor: jest.fn(() => Promise.resolve()) }
const revealCreativeRow = jest.fn()
const takeRetryDeletedIds = jest.fn(() => [])
const restoreRowDraggable = jest.fn()
const alertDialog = jest.fn()
const refreshRow = jest.fn()
const refreshChildren = jest.fn()

jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: apiQueue }))
jest.unstable_mockModule('../../queued_creative_row', () => ({ revealCreativeRow }))
jest.unstable_mockModule('../../background_creative_create', () => ({ takeRetryDeletedIds }))
jest.unstable_mockModule('../../../components/creative_tree_row_document_view', () => ({ restoreRowDraggable }))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog: jest.fn() }))
jest.unstable_mockModule('../tree_refresh', () => ({
  refreshRow,
  refreshChildren,
  attachTemplate: (template, tree) => tree.appendChild(template),
  hideRow: (tree) => { const row = tree.querySelector('.creative-row'); if (row) row.style.display = 'none' },
  showRow: (tree) => { const row = tree.querySelector('.creative-row'); if (row) row.style.display = '' },
}))

const { SAVE_FAILED, hideCurrent, closeEditor, beforeNewOrMove } = await import('../close_flow')

function buildRow(id, { rendered = true, parentId = '' } = {}) {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('creative-id', String(id))
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  tree.id = `creative-${id}`
  tree.dataset.id = String(id)
  tree.dataset.parentId = parentId
  if (rendered) {
    const rowEl = document.createElement('div')
    rowEl.className = 'creative-row'
    rowEl.style.display = 'none'
    tree.appendChild(rowEl)
  }
  row.appendChild(tree)
  document.getElementById('creatives').appendChild(row)
  return { row, tree, rowEl: tree.querySelector('.creative-row') }
}

function input(value = '') {
  const el = document.createElement('input')
  el.value = value
  return el
}

function makeSession(currentTree, overrides = {}) {
  const form = document.createElement('form')
  form.dataset.creativeId = currentTree?.dataset.id || ''
  const template = document.createElement('div')
  template.style.display = 'block'
  return {
    form,
    template,
    currentTree,
    currentRowElement: currentTree?.closest('creative-tree-row') || null,
    parentInput: input(currentTree?.dataset.parentId || ''),
    closeSaveInProgress: false,
    uploadsPending: false,
    pendingSave: false,
    isDirty: false,
    editingPingInterval: null,
    saveQueue: { inFlight: null },
    typeEditor: {
      needsFlush: jest.fn(() => false),
      flush: jest.fn((save) => save()),
    },
    captureBufferSnapshot: jest.fn(() => ({ content: 'buffer' })),
    requestSave: jest.fn(() => Promise.resolve()),
    saveForm: jest.fn(() => Promise.resolve()),
    lexicalEditor: { getDeletedAttachments: jest.fn(() => []) },
    deleteAttachment: jest.fn(),
    updateActionButtonStates: jest.fn(),
    ...overrides,
  }
}

let events
function record(event) { events.push([event.type, event.detail.creativeId]) }

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div><span id="inline-save-status" data-label-error="Failed"></span>'
  events = []
  document.addEventListener('creative-editing:stop', record)
  jest.clearAllMocks()
  apiQueue.waitFor.mockImplementation(() => Promise.resolve())
  takeRetryDeletedIds.mockImplementation(() => [])
})

afterEach(() => {
  document.removeEventListener('creative-editing:stop', record)
})

describe('hideCurrent', () => {
  test('prevents the event default and resolves at once without an open row', async () => {
    const event = { preventDefault: jest.fn() }
    const session = makeSession(null)
    await expect(hideCurrent(session, event)).resolves.toBeUndefined()
    expect(event.preventDefault).toHaveBeenCalled()
    expect(session.updateActionButtonStates).not.toHaveBeenCalled()
  })

  test('closes a clean persisted row: waits on the queue, shows and refreshes it', async () => {
    const { tree, rowEl } = buildRow(1)
    const session = makeSession(tree)
    const promise = hideCurrent(session, false)
    expect(session.closeSaveInProgress).toBe(true)
    expect(session.currentTree).toBeNull()
    expect(session.currentRowElement).toBeNull()
    expect(session.template.style.display).toBe('none')
    expect(restoreRowDraggable).toHaveBeenCalledWith(tree)
    expect(session.updateActionButtonStates).toHaveBeenCalled()
    await expect(promise).resolves.toBeUndefined()

    expect(apiQueue.waitFor).toHaveBeenCalledWith(null)
    expect(session.closeSaveInProgress).toBe(false)
    expect(rowEl.style.display).toBe('')
    expect(refreshRow).toHaveBeenCalledWith(tree)
    expect(events).toEqual([['creative-editing:stop', 1]])
  })

  test('waits for the creative queue entry when asked to wait for the server', async () => {
    const { tree } = buildRow(4)
    await hideCurrent(makeSession(tree), undefined, { waitForServer: true })
    expect(apiQueue.waitFor).toHaveBeenCalledWith('creative_4')
  })

  test('flushes a dirty buffer through requestSave and reveals it on the row first', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, { pendingSave: true })
    session.typeEditor.needsFlush.mockReturnValue(true)
    await hideCurrent(session)
    expect(session.typeEditor.needsFlush).toHaveBeenCalledWith(true, false)
    expect(revealCreativeRow).toHaveBeenCalledWith(tree, { content: 'buffer' })
    expect(session.requestSave).toHaveBeenCalledWith(tree, '')
    expect(session.saveForm).not.toHaveBeenCalled()
  })

  test('flushes through saveForm when waiting for the server', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree)
    session.typeEditor.needsFlush.mockReturnValue(true)
    await hideCurrent(session, undefined, { waitForServer: true })
    expect(session.saveForm).toHaveBeenCalledWith(tree, '')
    expect(session.requestSave).not.toHaveBeenCalled()
  })

  test('lets an in-flight save settle and saves the edits made since', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, { isDirty: true, saveQueue: { inFlight: Promise.resolve({ ok: true }) } })
    session.typeEditor.needsFlush.mockReturnValue(true)
    await hideCurrent(session)
    expect(session.typeEditor.needsFlush).toHaveBeenNthCalledWith(1, false, true)
    expect(session.typeEditor.needsFlush).toHaveBeenNthCalledWith(2, true, false)
    expect(session.requestSave).toHaveBeenCalledTimes(1)
  })

  test('passes through an in-flight save when nothing changed since', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, { saveQueue: { inFlight: Promise.resolve({ ok: true }) } })
    session.typeEditor.needsFlush.mockReturnValueOnce(true).mockReturnValueOnce(false)
    await hideCurrent(session)
    expect(session.requestSave).not.toHaveBeenCalled()
    expect(events).toEqual([['creative-editing:stop', 1]])
  })

  test('recovers the draft onto the row when the in-flight save failed, alerting on a switch', async () => {
    const { tree, row, rowEl } = buildRow(1)
    rowEl.style.display = ''
    const session = makeSession(tree, { saveQueue: { inFlight: Promise.resolve({ ok: false }) } })
    session.form.dataset.saveFailedMessage = 'Could not save'
    session.typeEditor.needsFlush.mockReturnValue(true)
    const result = await hideCurrent(session, false, { switching: true })

    expect(result).toBe(SAVE_FAILED)
    expect(session.requestSave).not.toHaveBeenCalled()
    expect(session.currentTree).toBe(tree)
    expect(session.currentRowElement).toBe(row)
    expect(tree.draggable).toBe(false)
    expect(session.template.parentNode).toBe(tree)
    expect(session.template.style.display).toBe('block')
    expect(rowEl.style.display).toBe('none')
    expect(session.isDirty).toBe(true)
    expect(session.pendingSave).toBe(true)
    expect(document.getElementById('inline-save-status').dataset.state).toBe('error')
    expect(alertDialog).toHaveBeenCalledWith('Could not save')
    expect(events).toEqual([])
    expect(session.closeSaveInProgress).toBe(false)
  })

  test('recovers silently on a non-switching close and when no message is rendered', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree)
    session.form.dataset.saveFailedMessage = 'Could not save'
    apiQueue.waitFor.mockImplementation(() => Promise.resolve({ ok: false }))
    expect(await hideCurrent(session)).toBe(SAVE_FAILED)
    expect(alertDialog).not.toHaveBeenCalled()

    const { tree: other } = buildRow(2)
    const quiet = makeSession(other)
    expect(await hideCurrent(quiet, false, { switching: true })).toBe(SAVE_FAILED)
    expect(alertDialog).not.toHaveBeenCalled()
  })

  test('recovers when the flush rejects, keeping the previous row element for a bare tree', async () => {
    const tree = document.createElement('div')
    tree.className = 'creative-tree'
    tree.dataset.id = '9'
    document.getElementById('creatives').appendChild(tree)
    const session = makeSession(tree)
    const previousRow = document.createElement('creative-tree-row')
    apiQueue.waitFor.mockImplementation(() => {
      session.currentRowElement = previousRow
      return Promise.reject(new Error('down'))
    })
    expect(await hideCurrent(session)).toBe(SAVE_FAILED)
    expect(session.currentTree).toBe(tree)
    expect(session.currentRowElement).toBe(previousRow)
  })

  test('discards an emptied new row and deletes its removed uploads', async () => {
    const { tree, row } = buildRow(1)
    delete tree.dataset.id
    const session = makeSession(tree)
    session.form.dataset.creativeId = ''
    takeRetryDeletedIds.mockReturnValue(['retry-1'])
    session.lexicalEditor.getDeletedAttachments.mockReturnValue(['removed-1'])
    await hideCurrent(session)
    expect(takeRetryDeletedIds).toHaveBeenCalledWith(tree)
    expect(session.deleteAttachment.mock.calls.map((call) => call[0])).toEqual(['retry-1', 'removed-1'])
    expect(row.isConnected).toBe(false)
    expect(events).toEqual([['creative-editing:stop', null]])
  })

  test('discards a new row when the editor cannot report deleted uploads', async () => {
    const { tree, row } = buildRow(1)
    const session = makeSession(tree, { lexicalEditor: {} })
    session.form.dataset.creativeId = ''
    await hideCurrent(session)
    expect(session.deleteAttachment).not.toHaveBeenCalled()
    expect(row.isConnected).toBe(false)
  })

  test('refreshes the parent children when the saved row was never rendered', async () => {
    buildRow(10)
    const { tree } = buildRow(11, { rendered: false, parentId: '10' })
    const session = makeSession(tree)
    await hideCurrent(session)
    expect(refreshChildren).toHaveBeenCalledWith(document.getElementById('creative-10'))
    expect(refreshRow).not.toHaveBeenCalled()
  })

  test('does nothing more for an unrendered root row or a missing parent', async () => {
    const { tree } = buildRow(11, { rendered: false })
    await hideCurrent(makeSession(tree))
    const { tree: orphan } = buildRow(12, { rendered: false, parentId: '404' })
    await hideCurrent(makeSession(orphan))
    expect(refreshChildren).not.toHaveBeenCalled()
    expect(refreshRow).not.toHaveBeenCalled()
  })

  test('waits for pending uploads before flushing', async () => {
    const { tree } = buildRow(1)
    const session = makeSession(tree, { uploadsPending: true })
    const promise = hideCurrent(session)
    await Promise.resolve()
    expect(apiQueue.waitFor).not.toHaveBeenCalled()
    expect(session.closeSaveInProgress).toBe(true)
    session.resolveUploadCompletion()
    await promise
    expect(apiQueue.waitFor).toHaveBeenCalled()
    expect(session.closeSaveInProgress).toBe(false)
  })
})

describe('closeEditor', () => {
  test('tears the session down and announces the stop for a persisted row', () => {
    const { tree } = buildRow(3)
    const session = makeSession(tree, { isDirty: true, pendingSave: true, editingPingInterval: setInterval(() => {}, 1000) })
    closeEditor(session)
    expect(session.isDirty).toBe(false)
    expect(session.pendingSave).toBeNull()
    expect(session.editingPingInterval).toBeNull()
    expect(session.currentTree).toBeNull()
    expect(session.currentRowElement).toBeNull()
    expect(session.template.style.display).toBe('none')
    expect(session.updateActionButtonStates).toHaveBeenCalled()
    expect(events).toEqual([['creative-editing:stop', 3]])
  })

  test('announces nothing for a never-saved row', () => {
    const session = makeSession(null)
    closeEditor(session)
    expect(events).toEqual([])
  })
})

describe('beforeNewOrMove', () => {
  test('resolves true once the row closed', async () => {
    const { tree } = buildRow(1)
    await expect(beforeNewOrMove(makeSession(tree))).resolves.toBe(true)
  })

  test('resolves false when the close save failed', async () => {
    const { tree } = buildRow(1)
    apiQueue.waitFor.mockImplementation(() => Promise.resolve({ ok: false }))
    await expect(beforeNewOrMove(makeSession(tree))).resolves.toBe(false)
  })
})
