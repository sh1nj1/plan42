/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const { syncInlineEditorPadding, handleEditButtonClick, move } = await import('../row_navigation')
const { SAVE_FAILED } = await import('../close_flow')

function buildRow(id, { level = 1 } = {}) {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('creative-id', String(id))
  row.setAttribute('level', String(level))
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  tree.id = `creative-${id}`
  tree.dataset.id = String(id)
  const rowEl = document.createElement('div')
  rowEl.className = 'creative-row'
  tree.appendChild(rowEl)
  row.appendChild(tree)
  document.getElementById('creatives').appendChild(row)
  return { row, tree, rowEl }
}

function makeSession(overrides = {}) {
  const form = document.createElement('form')
  return {
    template: document.createElement('div'),
    form,
    currentTree: null,
    currentRowElement: null,
    closeSaveInProgress: false,
    editingPingInterval: null,
    editTickets: { waitToEdit: jest.fn(() => null) },
    hideCurrent: jest.fn(() => Promise.resolve()),
    loadCreative: jest.fn(),
    updateActionButtonStates: jest.fn(),
    typeEditor: { beforeMove: jest.fn(() => Promise.resolve(true)) },
    beforeNewOrMove: jest.fn(() => Promise.resolve(true)),
    persistQueuedSave: jest.fn(() => Promise.resolve()),
    lexicalEditor: { focus: jest.fn() },
    ...overrides,
  }
}

let events
function record(event) { events.push([event.type, event.detail.creativeId]) }

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div>'
  events = []
  document.addEventListener('creative-editing:start', record)
  document.addEventListener('creative-editing:stop', record)
})

afterEach(() => {
  document.removeEventListener('creative-editing:start', record)
  document.removeEventListener('creative-editing:stop', record)
})

function cleanup(session) {
  clearInterval(session.editingPingInterval)
}

describe('syncInlineEditorPadding', () => {
  test('is a no-op without a template', () => {
    expect(() => syncInlineEditorPadding({ template: null }, 3)).not.toThrow()
  })

  test('pads from a numeric level, a row element, or resets when there is no source', () => {
    const session = makeSession()
    syncInlineEditorPadding(session, 3)
    const fromNumber = session.template.style.paddingLeft
    expect(fromNumber).not.toBe('0px')

    const { row } = buildRow(1, { level: 3 })
    session.template.style.paddingLeft = ''
    syncInlineEditorPadding(session, row)
    expect(session.template.style.paddingLeft).toBe(fromNumber)

    syncInlineEditorPadding(session, null)
    expect(session.template.style.paddingLeft).toBe('0px')
  })
})

describe('handleEditButtonClick', () => {
  test('ignores a missing tree and clicks while a close save owns the form', async () => {
    const session = makeSession({ closeSaveInProgress: true })
    await handleEditButtonClick(session, null)
    const { tree } = buildRow(1)
    await handleEditButtonClick(session, tree)
    expect(session.editTickets.waitToEdit).not.toHaveBeenCalled()
    expect(session.currentTree).toBeNull()
  })

  test('yields when a later edit request took over while waiting on a pending create', async () => {
    const { tree } = buildRow(1)
    const session = makeSession({ editTickets: { waitToEdit: jest.fn(() => Promise.resolve(true)) } })
    await handleEditButtonClick(session, tree)
    expect(session.loadCreative).not.toHaveBeenCalled()
  })

  test('opens after the pending create resolves in its favour', async () => {
    const { tree } = buildRow(1)
    const session = makeSession({ editTickets: { waitToEdit: jest.fn(() => Promise.resolve(false)) } })
    await handleEditButtonClick(session, tree)
    expect(session.loadCreative).toHaveBeenCalledWith(tree)
    cleanup(session)
  })

  test('clicking the open row closes it', async () => {
    const { tree } = buildRow(1)
    const session = makeSession({ currentTree: tree })
    await handleEditButtonClick(session, tree)
    expect(session.hideCurrent).toHaveBeenCalledWith()
    expect(session.loadCreative).not.toHaveBeenCalled()
  })

  test('abandons the switch when the outgoing row failed to save', async () => {
    const { tree: open } = buildRow(1)
    const { tree } = buildRow(2)
    const session = makeSession({ currentTree: open, hideCurrent: jest.fn(() => Promise.resolve(SAVE_FAILED)) })
    await handleEditButtonClick(session, tree)
    expect(session.hideCurrent).toHaveBeenCalledWith(false, { switching: true })
    expect(session.currentTree).toBe(open)
    expect(session.loadCreative).not.toHaveBeenCalled()
  })

  test('opens the editor on the clicked row and announces editing', async () => {
    const { tree: open } = buildRow(1)
    const { tree, row, rowEl } = buildRow(2, { level: 2 })
    const session = makeSession({ currentTree: open })
    await handleEditButtonClick(session, tree)

    expect(session.currentTree).toBe(tree)
    expect(session.currentRowElement).toBe(row)
    expect(rowEl.style.display).toBe('none')
    expect(tree.draggable).toBe(false)
    expect(session.template.parentNode).toBe(tree)
    expect(session.template.style.display).toBe('block')
    expect(session.loadCreative).toHaveBeenCalledWith(tree)
    expect(session.updateActionButtonStates).toHaveBeenCalled()
    expect(events).toEqual([['creative-editing:start', 2]])
    expect(session.editingPingInterval).not.toBeNull()
    cleanup(session)
  })

  test('falls back to the row component creative-id when the tree has no data-id', async () => {
    const { tree } = buildRow(5)
    delete tree.dataset.id
    const session = makeSession()
    await handleEditButtonClick(session, tree)
    expect(events).toEqual([['creative-editing:start', 5]])
    cleanup(session)
  })
})

describe('move', () => {
  test('does nothing without an open row', async () => {
    const session = makeSession()
    await move(session, 1)
    expect(session.editTickets.waitToEdit).not.toHaveBeenCalled()
  })

  test('stays when the target is still being created and another request wins', async () => {
    const { tree: a } = buildRow(1)
    const { tree: b } = buildRow(2)
    const session = makeSession({ currentTree: a, editTickets: { waitToEdit: jest.fn(() => Promise.resolve(true)) } })
    await move(session, 1)
    expect(session.editTickets.waitToEdit).toHaveBeenCalledWith(b)
    expect(session.currentTree).toBe(a)
  })

  test('stays when the type editor blocks leaving the row', async () => {
    const { tree: a } = buildRow(1)
    buildRow(2)
    const session = makeSession({ currentTree: a, typeEditor: { beforeMove: jest.fn(() => Promise.resolve(false)) } })
    await move(session, 1)
    expect(session.currentTree).toBe(a)
    expect(session.persistQueuedSave).not.toHaveBeenCalled()
  })

  test('the beforeMove callback closes the row as a switch', async () => {
    const { tree: a } = buildRow(1)
    buildRow(2)
    const session = makeSession({ currentTree: a, typeEditor: { beforeMove: jest.fn(async (close) => { await close(); return false }) } })
    await move(session, 1)
    expect(session.hideCurrent).toHaveBeenCalledWith(false, { switching: true })
  })

  test('stays on a new row whose create failed', async () => {
    const { tree: a } = buildRow(1)
    buildRow(2)
    const session = makeSession({ currentTree: a, beforeNewOrMove: jest.fn(() => Promise.resolve(false)) })
    await move(session, 1)
    expect(session.beforeNewOrMove).toHaveBeenCalled()
    expect(session.currentTree).toBe(a)
  })

  test('stays on a persisted row whose queued save failed', async () => {
    const { tree: a } = buildRow(1)
    buildRow(2)
    const session = makeSession({ currentTree: a, persistQueuedSave: jest.fn(() => Promise.resolve({ ok: false })) })
    session.form.dataset.creativeId = '1'
    await move(session, 1)
    expect(session.persistQueuedSave).toHaveBeenCalledWith(a)
    expect(session.beforeNewOrMove).not.toHaveBeenCalled()
    expect(session.currentTree).toBe(a)
  })

  test('moves down from a persisted row: shows it, releases it and opens the next one', async () => {
    const { tree: a, rowEl: aRow } = buildRow(1)
    const { tree: b, rowEl: bRow } = buildRow(2)
    aRow.style.display = 'none'
    const session = makeSession({ currentTree: a })
    session.form.dataset.creativeId = '1'
    await move(session, 1)

    expect(session.currentTree).toBe(b)
    expect(bRow.style.display).toBe('none')
    expect(aRow.style.display).toBe('')
    expect(session.template.parentNode).toBe(b)
    expect(session.template.style.display).toBe('block')
    expect(session.loadCreative).toHaveBeenCalledWith(b)
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
    expect(events).toEqual([['creative-editing:stop', 1], ['creative-editing:start', 2]])
    expect(session.updateActionButtonStates).toHaveBeenCalled()
    cleanup(session)
  })

  test('moving up focuses the start of the editor when supported', async () => {
    const { tree: a } = buildRow(1)
    const { tree: b } = buildRow(2)
    const focusAtStart = jest.fn()
    const session = makeSession({ currentTree: b, lexicalEditor: { focus: jest.fn(), focusAtStart } })
    session.form.dataset.creativeId = '2'
    await move(session, -1)
    expect(session.currentTree).toBe(a)
    expect(focusAtStart).toHaveBeenCalled()
    expect(session.lexicalEditor.focus).not.toHaveBeenCalled()
    cleanup(session)
  })

  test('moving up without focusAtStart falls back to focus', async () => {
    buildRow(1)
    const { tree: b } = buildRow(2)
    const session = makeSession({ currentTree: b })
    session.form.dataset.creativeId = '2'
    await move(session, -1)
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
    cleanup(session)
  })

  test('leaving a new row does not re-show it and announces nothing without an id', async () => {
    const { tree: a, rowEl: aRow } = buildRow(1)
    delete a.dataset.id
    aRow.style.display = 'none'
    const { tree: b } = buildRow(2)
    delete b.dataset.id
    const session = makeSession({ currentTree: a })
    await move(session, 1)
    expect(session.beforeNewOrMove).toHaveBeenCalled()
    expect(aRow.style.display).toBe('none')
    expect(events).toEqual([['creative-editing:start', 2]])
    cleanup(session)
  })

  test('announces the stop with the form id when the outgoing tree has none', async () => {
    const { tree: a } = buildRow(1)
    delete a.dataset.id
    buildRow(2)
    const session = makeSession({ currentTree: a })
    session.form.dataset.creativeId = '1'
    await move(session, 1)
    expect(events[0]).toEqual(['creative-editing:stop', 1])
    cleanup(session)
  })
})
