/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const creativesApi = { save: jest.fn() }
const revealCreativeRow = jest.fn()
const copyEditorIcons = jest.fn()
const trackCreate = jest.fn((tree, promise) => promise)
const postNewCreative = jest.fn()
const deferRowAnchor = jest.fn((tree, afterId, afterInput) => { afterInput.value = afterId || '' })
const takeDeferredAnchor = jest.fn()
const takeRetryDeletedIds = jest.fn(() => [])
const bindPersistedTree = jest.fn()
const restoreRowDraggable = jest.fn()
const creativeSaveSnapshotIsEmpty = jest.fn(() => false)
const alertDialog = jest.fn()
const hideTreeEmptyState = jest.fn()
const refreshRow = jest.fn()
const syncInlineEditorPadding = jest.fn()
const computeNewRowLevel = jest.fn(() => 2)

jest.unstable_mockModule('../../../lib/api/creatives', () => ({ default: creativesApi }))
jest.unstable_mockModule('../../queued_creative_row', () => ({ revealCreativeRow }))
jest.unstable_mockModule('../../creative_inline_dataset', () => ({ copyEditorIcons }))
jest.unstable_mockModule('../../background_creative_create', () => ({
  trackCreate, postNewCreative, deferRowAnchor, takeDeferredAnchor, takeRetryDeletedIds,
}))
jest.unstable_mockModule('../../persisted_creative_tree', () => ({ bindPersistedTree }))
jest.unstable_mockModule('../../../components/creative_tree_row_document_view', () => ({ restoreRowDraggable }))
jest.unstable_mockModule('../../creative_save_state', () => ({ creativeSaveSnapshotIsEmpty }))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog: jest.fn() }))
jest.unstable_mockModule('../../creative_tree_empty_state', () => ({ hideTreeEmptyState, restoreTreeEmptyState: jest.fn() }))
jest.unstable_mockModule('../tree_refresh', () => ({
  refreshRow,
  attachTemplate: (template, tree) => tree.appendChild(template),
  hideRow: (tree) => { const row = tree.querySelector('.creative-row'); if (row) row.style.display = 'none' },
  showRow: (tree) => { const row = tree.querySelector('.creative-row'); if (row) row.style.display = '' },
}))
jest.unstable_mockModule('../close_flow', () => ({ SAVE_FAILED: 'save-failed' }))
jest.unstable_mockModule('../row_navigation', () => ({ syncInlineEditorPadding }))
jest.unstable_mockModule('../structure_ops', () => ({ computeNewRowLevel }))

const { adoptCreatedTree, applyDeferredAnchor, addNew, addChild, startNew } = await import('../row_creation')
const { defineTreeRowStub, appendExistingRow, flush } = await import('../../__tests__/support/inline_editor_dom')

const flushPromises = () => new Promise((resolve) => setTimeout(resolve, 0))

function input(value = '', type = 'text') {
  const el = document.createElement('input')
  el.type = type
  el.value = value
  return el
}

function makeSession(currentTree = null, overrides = {}) {
  const form = document.createElement('form')
  form.action = '/creatives/1'
  form.dataset.creativeId = currentTree?.dataset.id || ''
  const template = document.createElement('div')
  template.style.display = 'block'
  const descriptionInput = input('<p>draft</p>')
  descriptionInput.name = 'creative[description]'
  form.appendChild(descriptionInput)
  const progressHidden = input('0', 'hidden')
  progressHidden.name = 'creative[progress]'
  form.appendChild(progressHidden)
  const progressInput = input('1', 'checkbox')
  progressInput.checked = true
  return {
    form,
    template,
    currentTree,
    currentRowElement: currentTree?.closest('creative-tree-row') || null,
    descriptionInput,
    progressInput,
    methodInput: input('patch'),
    parentInput: input(currentTree?.dataset.parentId || ''),
    beforeInput: input('b'),
    afterInput: input('a'),
    childInput: input('c'),
    unconvertBtn: document.createElement('button'),
    addNewInProgress: false,
    closeSaveInProgress: false,
    uploadsPending: false,
    isDirty: true,
    pendingSave: true,
    originalProgress: 1,
    saveQueue: { saving: false, cancelTimer: jest.fn() },
    typeEditor: { value: undefined, load: jest.fn(), beforeMove: jest.fn(() => Promise.resolve(true)) },
    editTickets: { take: jest.fn() },
    lexicalEditor: { reset: jest.fn(), focus: jest.fn(), getDeletedAttachments: jest.fn(() => []) },
    captureBufferSnapshot: jest.fn(() => ({ content: '<p>draft</p>', persistProgress: false })),
    hideCurrent: jest.fn(() => Promise.resolve()),
    beforeNewOrMove: jest.fn(() => Promise.resolve(true)),
    persistQueuedSave: jest.fn(() => Promise.resolve()),
    startNew: jest.fn(),
    resetOriginTracking: jest.fn(),
    updateActionButtonStates: jest.fn(),
    deleteAttachment: jest.fn(),
    ...overrides,
  }
}

function existingRow(id, { container, parentId = '' } = {}) {
  const result = appendExistingRow(id, container)
  result.tree.dataset.parentId = parentId
  return result
}

function childrenContainer(id, { collapsed = false } = {}) {
  const container = document.createElement('div')
  container.className = 'creative-children'
  container.id = `creative-children-${id}`
  if (collapsed) container.style.display = 'none'
  document.querySelector(`creative-tree-row[creative-id="${id}"]`).after(container)
  return container
}

let events
function record(event) { events.push([event.type, event.detail.creativeId]) }

beforeAll(() => defineTreeRowStub())

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div><span id="inline-save-status" data-state="saved">Saved</span>'
  jest.clearAllMocks()
  creativeSaveSnapshotIsEmpty.mockImplementation(() => false)
  takeRetryDeletedIds.mockImplementation(() => [])
  computeNewRowLevel.mockImplementation(() => 2)
  events = []
  document.addEventListener('creative-editing:start', record)
  document.addEventListener('creative-editing:stop', record)
})

afterEach(() => {
  document.removeEventListener('creative-editing:start', record)
  document.removeEventListener('creative-editing:stop', record)
  jest.useRealTimers()
})

describe('adoptCreatedTree', () => {
  test('binds the tree, deletes retried uploads and refreshes the parent row', () => {
    existingRow(1)
    const { tree } = existingRow(2, { parentId: '1' })
    takeRetryDeletedIds.mockReturnValue(['x', 'y'])
    const session = makeSession()
    const fallbackRow = document.createElement('div')
    adoptCreatedTree(session, tree, { id: 2 }, { parentId: '1', fallbackRow })
    expect(bindPersistedTree).toHaveBeenCalledWith(tree, { id: 2 }, '1', fallbackRow)
    expect(session.deleteAttachment.mock.calls.map((c) => c[0])).toEqual(['x', 'y'])
    expect(refreshRow).toHaveBeenCalledWith(document.getElementById('creative-1'))
  })

  test('refreshes no parent for a root row', () => {
    const { tree } = existingRow(2)
    adoptCreatedTree(makeSession(), tree, { id: 2 }, { parentId: '' })
    expect(bindPersistedTree).toHaveBeenCalledWith(tree, { id: 2 }, '', null)
    expect(refreshRow).not.toHaveBeenCalled()
  })
})

describe('applyDeferredAnchor', () => {
  test('returns undefined when the row has no deferred anchor', () => {
    takeDeferredAnchor.mockReturnValue(undefined)
    expect(applyDeferredAnchor(makeSession(), {})).toBeUndefined()
  })

  test('positions an unsaved row from the resolved anchor', async () => {
    const session = makeSession()
    takeDeferredAnchor.mockReturnValue(Promise.resolve({ afterId: '7', beforeId: '8' }))
    await applyDeferredAnchor(session, {})
    expect(session.afterInput.value).toBe('7')
    expect(session.beforeInput.value).toBe('8')
  })

  test('ignores an empty anchor and a row that got saved meanwhile', async () => {
    const session = makeSession()
    takeDeferredAnchor.mockReturnValue(Promise.resolve(null))
    await applyDeferredAnchor(session, {})
    expect(session.afterInput.value).toBe('a')

    session.form.dataset.creativeId = '5'
    takeDeferredAnchor.mockReturnValue(Promise.resolve({ afterId: '7', beforeId: '8' }))
    await applyDeferredAnchor(session, {})
    expect(session.afterInput.value).toBe('a')
  })
})

describe('addNew', () => {
  test('does nothing without an open row or while another add runs', async () => {
    await addNew(makeSession())
    const { tree } = existingRow(1)
    const session = makeSession(tree, { addNewInProgress: true })
    await addNew(session)
    expect(session.editTickets.take).not.toHaveBeenCalled()
  })

  test('releases the double-add guard after 300ms even when the add is abandoned', async () => {
    jest.useFakeTimers()
    const { tree } = existingRow(1)
    const session = makeSession(tree, { typeEditor: { beforeMove: jest.fn(() => Promise.resolve(false)) } })
    await addNew(session)
    expect(session.editTickets.take).toHaveBeenCalled()
    expect(session.startNew).not.toHaveBeenCalled()
    expect(session.addNewInProgress).toBe(true)
    jest.advanceTimersByTime(300)
    expect(session.addNewInProgress).toBe(false)
  })

  test('the type editor close callback switches away from the row', async () => {
    const { tree } = existingRow(1)
    const session = makeSession(tree, { typeEditor: { beforeMove: jest.fn(async (close) => { await close(); return false }) } })
    await addNew(session)
    expect(session.hideCurrent).toHaveBeenCalledWith(false, { switching: true })
  })

  test('stays on a persisted row whose queued save failed', async () => {
    const { tree } = existingRow(1)
    const session = makeSession(tree, { persistQueuedSave: jest.fn(() => Promise.resolve({ ok: false })) })
    await addNew(session)
    expect(session.persistQueuedSave).toHaveBeenCalledWith(tree)
    expect(session.startNew).not.toHaveBeenCalled()
  })

  test('opens a sibling after a persisted row and shows the row again', async () => {
    existingRow(10)
    const parentChildren = childrenContainer('10')
    const { tree, row } = existingRow(1, { container: parentChildren, parentId: '10' })
    row.style.display = 'none'
    const { rowComponent: next } = existingRow(2, { container: parentChildren, parentId: '10' })
    const session = makeSession(tree)
    await addNew(session)
    expect(row.style.display).toBe('')
    expect(session.startNew).toHaveBeenCalledWith({
      parentId: '10', container: parentChildren, insertBefore: next, beforeId: '', afterId: '1',
    })
    expect(session.addNewInProgress).toBe(false)
  })

  test('opens the new row as the first child of an expanded row with children', async () => {
    const { tree } = existingRow(1)
    const children = childrenContainer('1')
    const { rowComponent: firstChild } = existingRow(5, { container: children, parentId: '1' })
    const session = makeSession(tree)
    await addNew(session)
    expect(session.startNew).toHaveBeenCalledWith({
      parentId: '1', container: children, insertBefore: firstChild, beforeId: '5', afterId: '',
    })
  })

  test('opens a sibling after a collapsed row and skips its children block', async () => {
    const { tree } = existingRow(1)
    const children = childrenContainer('1', { collapsed: true })
    existingRow(5, { container: children, parentId: '1' })
    const { rowComponent: next } = existingRow(2)
    tree.querySelector('.creative-row').remove()
    const session = makeSession(tree)
    await addNew(session)
    expect(session.startNew).toHaveBeenCalledWith({
      parentId: '', container: document.getElementById('creatives'), insertBefore: next, beforeId: '', afterId: '1',
    })
  })

  test('a new row with content is created in the background and the next row opens at once', async () => {
    const { tree } = existingRow(1)
    delete tree.dataset.id
    const anchor = Promise.resolve({ afterId: '1', beforeId: '' })
    postNewCreative.mockReturnValue(anchor)
    const session = makeSession(tree)
    session.form.dataset.creativeId = ''
    session.form.dataset.saveFailedMessage = 'Create failed'
    session.lexicalEditor.getDeletedAttachments.mockReturnValue(['gone'])
    await addNew(session)
    await flushPromises()

    expect(revealCreativeRow).toHaveBeenCalledWith(tree, { content: '<p>draft</p>', persistProgress: false })
    expect(tree.dataset.saveState).toBe('pending')
    expect(session.isDirty).toBe(false)
    expect(session.pendingSave).toBe(false)
    expect(session.saveQueue.cancelTimer).toHaveBeenCalled()
    expect(session.template.style.display).toBe('none')
    expect(events).toEqual([['creative-editing:stop', null]])
    expect(session.beforeNewOrMove).not.toHaveBeenCalled()

    const [postedTree, request, fallback, callbacks] = postNewCreative.mock.calls[0]
    expect(postedTree).toBe(tree)
    expect(request.action).toBe(session.form.action)
    expect(request.body.get('creative[description]')).toBe('<p>draft</p>')
    expect(request.body.has('creative[progress]')).toBe(false)
    expect(request.deletedIds).toEqual(['gone'])
    expect(fallback).toEqual({ afterId: 'a', beforeId: 'b' })
    expect(callbacks.save).toBe(creativesApi.save)
    expect(trackCreate).toHaveBeenCalledWith(tree, anchor)
    expect(session.startNew).toHaveBeenCalledWith(expect.objectContaining({ afterId: anchor, parentId: '' }))
    expect(session.addNewInProgress).toBe(false)

    // The POST lands while the editor is on the next row.
    session.currentTree = document.createElement('div')
    callbacks.created({ id: 9 })
    expect(bindPersistedTree).toHaveBeenCalledWith(tree, { id: 9 }, '', null)
    expect(restoreRowDraggable).toHaveBeenCalledWith(tree)
    expect(refreshRow).toHaveBeenCalledWith(tree)
    expect(session.deleteAttachment).toHaveBeenCalledWith('gone', 0, ['gone'])
    expect(session.updateActionButtonStates).toHaveBeenCalledTimes(1)

    callbacks.failed()
    expect(alertDialog).toHaveBeenCalledWith('Create failed')
  })

  test('a background create keeps a changed progress and skips button updates once closed', async () => {
    const { tree } = existingRow(1)
    delete tree.dataset.id
    postNewCreative.mockReturnValue(Promise.resolve(null))
    const session = makeSession(tree, {
      captureBufferSnapshot: jest.fn(() => ({ content: 'x', persistProgress: true })),
      lexicalEditor: { reset: jest.fn(), focus: jest.fn() },
    })
    session.form.dataset.creativeId = ''
    await addNew(session)
    const [, request, , callbacks] = postNewCreative.mock.calls[0]
    expect(request.body.get('creative[progress]')).toBe('0')
    expect(request.deletedIds).toEqual([])
    callbacks.created({ id: 9 })
    expect(session.updateActionButtonStates).not.toHaveBeenCalled()
    expect(callbacks.failed()).toBeFalsy()
    expect(alertDialog).not.toHaveBeenCalled()
  })

  test.each([
    ['uploads are pending', { uploadsPending: true }],
    ['a save is in flight', { saveQueue: { saving: true, cancelTimer: jest.fn() } }],
    ['a type was chosen', { typeEditor: { value: 'task', beforeMove: () => Promise.resolve(true) } }],
  ])('a new row falls back to the blocking save when %s', async (_label, overrides) => {
    const { tree } = existingRow(1)
    delete tree.dataset.id
    const session = makeSession(tree, overrides)
    session.form.dataset.creativeId = ''
    await addNew(session)
    await flushPromises()
    expect(postNewCreative).not.toHaveBeenCalled()
    expect(session.beforeNewOrMove).toHaveBeenCalled()
    // No anchor promise: the sibling is placed after the (still id-less) row.
    expect(session.startNew).toHaveBeenCalledWith(expect.objectContaining({ parentId: '', insertBefore: null, afterId: undefined }))
  })

  test('an empty new row is cleaned up, and a failed flush keeps the editor put', async () => {
    const { tree } = existingRow(1)
    delete tree.dataset.id
    creativeSaveSnapshotIsEmpty.mockReturnValue(true)
    const session = makeSession(tree, { beforeNewOrMove: jest.fn(() => Promise.resolve(false)) })
    session.form.dataset.creativeId = ''
    await addNew(session)
    await flushPromises()
    expect(postNewCreative).not.toHaveBeenCalled()
    expect(session.persistQueuedSave).not.toHaveBeenCalled()
    expect(session.startNew).not.toHaveBeenCalled()
    expect(session.addNewInProgress).toBe(false)
  })
})

describe('addChild', () => {
  test('does nothing without an open row or when leaving the row is refused', async () => {
    await addChild(makeSession())
    const { tree } = existingRow(1)
    const session = makeSession(tree, { typeEditor: { beforeMove: () => Promise.resolve(false) } })
    await addChild(session)
    expect(session.editTickets.take).toHaveBeenCalled()
    expect(session.startNew).not.toHaveBeenCalled()
  })

  test('creates the children container when the row has none', async () => {
    const { tree, row } = existingRow(1)
    row.style.display = 'none'
    const session = makeSession(tree)
    await addChild(session)
    const container = document.getElementById('creative-children-1')
    expect(container.className).toBe('creative-children')
    expect(container.parentNode).toBe(tree)
    expect(row.style.display).toBe('')
    expect(session.startNew).toHaveBeenCalledWith({ parentId: '1', container, insertBefore: null, beforeId: '' })
  })

  test('opens the child before the existing first child', async () => {
    const { tree } = existingRow(1)
    tree.querySelector('.creative-row').remove()
    const children = childrenContainer('1')
    const { rowComponent: first } = existingRow(5, { container: children, parentId: '1' })
    const session = makeSession(tree)
    await addChild(session)
    expect(session.startNew).toHaveBeenCalledWith({ parentId: '1', container: children, insertBefore: first, beforeId: '5' })
  })

  test('a new row is flushed first and the child opens only if that succeeded', async () => {
    const { tree } = existingRow(1)
    const session = makeSession(tree)
    session.form.dataset.creativeId = ''
    await addChild(session)
    await flushPromises()
    expect(session.persistQueuedSave).not.toHaveBeenCalled()
    expect(session.startNew).toHaveBeenCalledWith(expect.objectContaining({ parentId: '1' }))

    const stuck = makeSession(tree, { beforeNewOrMove: jest.fn(() => Promise.resolve(false)) })
    stuck.form.dataset.creativeId = ''
    await addChild(stuck)
    await flushPromises()
    expect(stuck.startNew).not.toHaveBeenCalled()
  })
})

describe('startNew', () => {
  test('refuses while a close save owns the form', () => {
    const session = makeSession()
    session.closeSaveInProgress = true
    expect(startNew(session, { parentId: '' })).toBeUndefined()
    expect(session.editTickets.take).not.toHaveBeenCalled()
    expect(document.querySelector('creative-tree-row')).toBeNull()
  })

  test('opens a blank root row at the end of #creatives', async () => {
    existingRow(1)
    const session = makeSession()
    startNew(session, { parentId: '', container: null, insertBefore: null, beforeId: '', afterId: '1', childId: '' })
    expect(session.editTickets.take).toHaveBeenCalled()
    expect(session.resetOriginTracking).toHaveBeenCalled()
    expect(session.typeEditor.load).toHaveBeenCalledWith()
    expect(hideTreeEmptyState).toHaveBeenCalled()
    expect(computeNewRowLevel).toHaveBeenCalledWith('', null, '1')

    const rowComponent = document.getElementById('creatives').lastElementChild
    expect(rowComponent.hasAttribute('is-root')).toBe(true)
    expect(rowComponent.isRoot).toBe(true)
    expect(rowComponent.parentId).toBeNull()
    expect(rowComponent.getAttribute('level')).toBe('2')
    expect(rowComponent.hasAttribute('can-write')).toBe(true)
    expect(rowComponent.hasAttribute('expanded')).toBe(true)
    expect(rowComponent.hasChildren).toBe(false)
    expect(copyEditorIcons).toHaveBeenCalledWith(rowComponent, document.getElementById('creatives'))

    await flush()
    const newTree = rowComponent.querySelector('.creative-tree')
    expect(session.currentTree).toBe(newTree)
    expect(session.currentRowElement).toBe(rowComponent)
    expect(newTree.dataset.parentId).toBe('')
    expect(newTree.dataset.level).toBe('2')
    expect(newTree.draggable).toBe(false)
    expect(syncInlineEditorPadding).toHaveBeenCalledWith(session, 2)
    expect(session.template.parentNode).toBe(newTree)
    expect(session.template.style.display).toBe('block')
    expect(session.form.getAttribute('action')).toBe('/creatives')
    expect(session.methodInput.value).toBe('')
    expect(session.form.dataset.creativeId).toBe('')
    expect(session.parentInput.value).toBe('')
    expect(session.beforeInput.value).toBe('')
    expect(deferRowAnchor).toHaveBeenCalledWith(newTree, '1', session.afterInput)
    expect(session.childInput.value).toBe('')
    expect(session.descriptionInput.value).toBe('')
    expect(session.lexicalEditor.reset).toHaveBeenCalled()
    expect(session.progressInput.checked).toBe(false)
    expect(session.originalProgress).toBe(0)
    expect(session.unconvertBtn.style.display).toBe('none')
    expect(session.pendingSave).toBe(false)
    expect(session.isDirty).toBe(false)
    expect(document.getElementById('inline-save-status').dataset.state).toBe('')
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
    expect(session.updateActionButtonStates).toHaveBeenCalled()
    expect(events).toEqual([['creative-editing:start', null]])
  })

  test('nests under a parent, flags it and inserts before a reference tree', async () => {
    const { rowComponent: parentRow, tree: parentTree } = existingRow(1)
    parentRow.requestUpdate = jest.fn()
    parentRow.dataset.editIconHtml = '<svg></svg>'
    const children = childrenContainer('1')
    const { rowComponent: firstChild, tree: firstTree } = existingRow(5, { container: children, parentId: '1' })
    const session = makeSession(null, { childInput: null, unconvertBtn: null })
    // Both a tree container and a tree reference resolve to their row components.
    startNew(session, { parentId: '1', container: firstTree, insertBefore: firstTree, beforeId: '5', afterId: '', childId: '' })

    const rowComponent = firstChild.previousElementSibling
    expect(rowComponent.parentNode).toBe(children)
    expect(parentTree.contains(rowComponent)).toBe(false)
    expect(rowComponent.getAttribute('parent-id')).toBe('1')
    expect(rowComponent.parentId).toBe('1')
    expect(rowComponent.isRoot).toBe(false)
    expect(copyEditorIcons).toHaveBeenCalledWith(rowComponent, parentRow)

    await flush()
    expect(session.currentRowElement).toBe(rowComponent)
    expect(parentRow.hasAttribute('has-children')).toBe(true)
    expect(parentRow.hasChildren).toBe(true)
    expect(parentRow.requestUpdate).toHaveBeenCalled()
    expect(session.parentInput.value).toBe('1')
    expect(session.beforeInput.value).toBe('5')
  })

  test('resolves a row component container to its parent and tolerates a missing parent row', async () => {
    const { rowComponent } = existingRow(1)
    const session = makeSession()
    startNew(session, { parentId: '404', container: rowComponent, insertBefore: null, beforeId: '', afterId: '', childId: '9' })
    const created = document.getElementById('creatives').lastElementChild
    expect(created).not.toBe(rowComponent)
    await flush()
    expect(session.currentRowElement).toBe(created)
    expect(session.childInput.value).toBe('9')
  })

  test('keeps a creative-tree container that has no parent node and a bare reference node', async () => {
    const detachedTree = document.createElement('div')
    detachedTree.className = 'creative-tree'
    const reference = document.createElement('div')
    reference.className = 'creative-tree'
    detachedTree.appendChild(reference)
    const session = makeSession()
    startNew(session, { parentId: '', container: detachedTree, insertBefore: reference })
    expect(detachedTree.firstElementChild.tagName).toBe('CREATIVE-TREE-ROW')
    expect(detachedTree.firstElementChild.nextElementSibling).toBe(reference)
  })

  test('finalizes on updateComplete when the row component provides it', async () => {
    const proto = customElements.get('creative-tree-row').prototype
    Object.defineProperty(proto, 'updateComplete', { get: () => Promise.resolve(true), configurable: true })
    try {
      const session = makeSession()
      startNew(session, { parentId: '' })
      await flushPromises()
      expect(session.currentRowElement).toBe(document.getElementById('creatives').lastElementChild)
    } finally {
      delete proto.updateComplete
    }
  })

  test('does not finalize a row whose tree disappeared before it rendered', async () => {
    const proto = customElements.get('creative-tree-row').prototype
    Object.defineProperty(proto, 'updateComplete', { get: () => Promise.resolve(true), configurable: true })
    try {
      const session = makeSession()
      startNew(session, { parentId: '' })
      document.getElementById('creatives').lastElementChild.querySelector('.creative-tree').remove()
      await flushPromises()
      expect(session.currentTree).toBeNull()
      expect(session.updateActionButtonStates).not.toHaveBeenCalled()
    } finally {
      delete proto.updateComplete
    }
  })

  test('closes the open row first and opens the new one once it is released', async () => {
    const { tree } = existingRow(1)
    const session = makeSession(tree)
    await startNew(session, { parentId: '' })
    expect(session.hideCurrent).toHaveBeenCalledWith(false, { switching: true })
    expect(document.querySelectorAll('creative-tree-row')).toHaveLength(2)
  })

  test('stays on the open row when its close save failed', async () => {
    const { tree } = existingRow(1)
    const session = makeSession(tree, { hideCurrent: jest.fn(() => Promise.resolve('save-failed')) })
    await expect(startNew(session, { parentId: '' })).resolves.toBeUndefined()
    expect(document.querySelectorAll('creative-tree-row')).toHaveLength(1)
  })
})
