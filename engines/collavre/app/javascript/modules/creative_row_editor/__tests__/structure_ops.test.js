/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const dropDeferredAnchor = jest.fn()
const updateParentChildrenState = jest.fn()
const syncInlineEditorPadding = jest.fn()

jest.unstable_mockModule('../../background_creative_create', () => ({ dropDeferredAnchor }))
jest.unstable_mockModule('../tree_refresh', () => ({ updateParentChildrenState }))
jest.unstable_mockModule('../row_navigation', () => ({ syncInlineEditorPadding }))

const { computeNewRowLevel, levelDown, levelUp } = await import('../structure_ops')

function buildRow(id, { container = document.getElementById('creatives'), level = 1, parentId = '' } = {}) {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('creative-id', String(id))
  row.setAttribute('level', String(level))
  if (parentId) row.setAttribute('parent-id', parentId)
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  tree.id = `creative-${id}`
  tree.dataset.id = String(id)
  tree.dataset.level = String(level)
  if (parentId) tree.dataset.parentId = parentId
  row.appendChild(tree)
  container.appendChild(row)
  return { row, tree }
}

function buildChildren(parentId) {
  const children = document.createElement('div')
  children.className = 'creative-children'
  children.id = `creative-children-${parentId}`
  const parentRow = document.querySelector(`creative-tree-row[creative-id="${parentId}"]`)
  parentRow.after(children)
  return children
}

function input(value = '') {
  const el = document.createElement('input')
  el.value = value
  return el
}

function makeSession(currentTree, overrides = {}) {
  return {
    template: document.createElement('div'),
    currentTree,
    currentRowElement: currentTree ? currentTree.closest('creative-tree-row') : null,
    parentInput: input('stale'),
    beforeInput: input('stale'),
    afterInput: input('stale'),
    childInput: input('stale'),
    pendingSave: false,
    scheduleSave: jest.fn(),
    updateActionButtonStates: jest.fn(),
    lexicalEditor: { focus: jest.fn() },
    editTickets: { afterCreate: jest.fn() },
    ...overrides,
  }
}

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div>'
  jest.clearAllMocks()
})

describe('computeNewRowLevel', () => {
  test('nests one below a rendered parent row', () => {
    buildRow(1, { level: 3 })
    expect(computeNewRowLevel('1', null, '')).toBe(4)
  })

  test('falls back to the parent tree data-level when no row component is found', () => {
    const tree = document.createElement('div')
    tree.id = 'creative-7'
    tree.dataset.level = '2'
    document.body.appendChild(tree)
    expect(computeNewRowLevel('7', null, '')).toBe(3)
  })

  test('defaults to level 2 when the parent level is unknown or unparsable', () => {
    const log = jest.spyOn(console, 'log').mockImplementation(() => {})
    expect(computeNewRowLevel('404', null, '')).toBe(2)
    const tree = document.createElement('div')
    tree.id = 'creative-8'
    tree.dataset.level = 'abc'
    document.body.appendChild(tree)
    expect(computeNewRowLevel('8', null, '')).toBe(2)
    expect(log).toHaveBeenCalledWith('use default level 2')
    log.mockRestore()
  })

  test('uses the reference node level for a root-level insert', () => {
    const { row } = buildRow(1, { level: 3 })
    expect(computeNewRowLevel('', row, '')).toBe(3)
  })

  test('uses the after-row level when there is no reference node', () => {
    buildRow(5, { level: 2 })
    expect(computeNewRowLevel('', null, '5')).toBe(2)
  })

  test('reads null when there is nothing to read the level from', () => {
    expect(computeNewRowLevel('', null, '')).toBeNull()
  })
})

describe('levelDown', () => {
  test('does nothing without an open row or a previous sibling', () => {
    levelDown(makeSession(null))
    const { tree } = buildRow(1)
    const session = makeSession(tree)
    levelDown(session)
    expect(session.scheduleSave).not.toHaveBeenCalled()
  })

  test('waits for a previous row still being created and retries only if it is still above', () => {
    const { tree: prevTree } = buildRow(1)
    delete prevTree.dataset.id
    const { tree } = buildRow(2)
    const session = makeSession(tree)
    levelDown(session)
    expect(session.editTickets.afterCreate).toHaveBeenCalledWith(prevTree, expect.any(Function))
    expect(session.scheduleSave).not.toHaveBeenCalled()

    // The open row moved away meanwhile: the retry is abandoned.
    session.currentTree = prevTree
    expect(session.editTickets.afterCreate.mock.calls[0][1]()).toBe(false)

    // Still right below and the previous row now has an id: it nests.
    session.currentTree = tree
    prevTree.dataset.id = '1'
    session.editTickets.afterCreate.mock.calls[0][1]()
    expect(tree.dataset.parentId).toBe('1')
  })

  test('refuses when the previous row is already the parent', () => {
    const { tree: prevTree } = buildRow(1)
    const { tree } = buildRow(2)
    tree.dataset.parentId = '1'
    levelDown(makeSession(tree))
    expect(prevTree.closest('creative-tree-row').nextElementSibling).toBe(tree.closest('creative-tree-row'))
  })

  test('nests the open row under the previous root row', () => {
    buildRow(1)
    const { tree, row } = buildRow(2)
    buildRow(3)
    const session = makeSession(tree)
    levelDown(session)

    const children = document.getElementById('creative-children-1')
    expect(children.contains(row)).toBe(true)
    expect(tree.dataset.parentId).toBe('1')
    expect(row.getAttribute('parent-id')).toBe('1')
    expect(row.parentId).toBe('1')
    expect(row.isRoot).toBe(false)
    expect(tree.dataset.level).toBe('2')
    expect(syncInlineEditorPadding).toHaveBeenCalledWith(session, 2)
    expect(dropDeferredAnchor).toHaveBeenCalledWith(tree)
    expect(updateParentChildrenState).toHaveBeenCalledTimes(1)
    expect(updateParentChildrenState).toHaveBeenCalledWith('1')
    expect(session.parentInput.value).toBe('1')
    expect(session.beforeInput.value).toBe('')
    expect(session.afterInput.value).toBe('')
    expect(session.childInput.value).toBe('')
    expect(session.pendingSave).toBe(true)
    expect(session.scheduleSave).toHaveBeenCalledTimes(1)
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
    expect(session.updateActionButtonStates).toHaveBeenCalled()
  })

  test('also refreshes the old parent when nesting a child under its previous sibling', () => {
    buildRow(10)
    const children = buildChildren('10')
    buildRow(11, { container: children, level: 2, parentId: '10' })
    const { tree, row } = buildRow(12, { container: children, level: 2, parentId: '10' })
    row.requestUpdate = jest.fn()
    const session = makeSession(tree, { childInput: null })
    levelDown(session)
    expect(tree.dataset.parentId).toBe('11')
    expect(updateParentChildrenState).toHaveBeenCalledWith('11')
    expect(updateParentChildrenState).toHaveBeenCalledWith('10')
    expect(tree.dataset.level).toBe('3')
    expect(row.requestUpdate).toHaveBeenCalled()
  })
})

describe('levelUp', () => {
  test('does nothing without an open row, a parent, or a rendered parent', () => {
    levelUp(makeSession(null))
    const { tree } = buildRow(1)
    const session = makeSession(tree)
    levelUp(session)
    tree.dataset.parentId = '404'
    levelUp(session)
    expect(session.scheduleSave).not.toHaveBeenCalled()
  })

  test('moves a child out to the root, after its parent block', () => {
    buildRow(1)
    const children = buildChildren('1')
    const { tree, row } = buildRow(2, { container: children, level: 2, parentId: '1' })
    buildRow(3)
    const session = makeSession(tree)
    levelUp(session)

    const root = document.getElementById('creatives')
    expect(row.parentNode).toBe(root)
    expect(children.nextElementSibling).toBe(row)
    expect(tree.dataset.parentId).toBeUndefined()
    expect(row.hasAttribute('parent-id')).toBe(false)
    expect(row.hasAttribute('is-root')).toBe(true)
    expect(row.isRoot).toBe(true)
    expect(row.parentId).toBeNull()
    expect(tree.dataset.level).toBe('1')
    expect(updateParentChildrenState).toHaveBeenCalledWith('1')
    expect(updateParentChildrenState).toHaveBeenCalledWith('')
    expect(session.parentInput.value).toBe('')
    expect(session.beforeInput.value).toBe('3')
    expect(session.afterInput.value).toBe('1')
  })

  test('moves a grandchild up into its grandparent and expands that container', () => {
    buildRow(1)
    const outer = buildChildren('1')
    outer.style.display = 'none'
    buildRow(2, { container: outer, level: 2, parentId: '1' })
    const inner = buildChildren('2')
    const { tree, row } = buildRow(3, { container: inner, level: 3, parentId: '2' })
    const session = makeSession(tree)
    levelUp(session)

    expect(row.parentNode).toBe(outer)
    expect(outer.style.display).toBe('')
    expect(tree.dataset.parentId).toBe('1')
    expect(row.getAttribute('parent-id')).toBe('1')
    expect(tree.dataset.level).toBe('2')
    expect(session.parentInput.value).toBe('1')
    expect(updateParentChildrenState).toHaveBeenCalledWith('2')
    expect(updateParentChildrenState).toHaveBeenCalledWith('1')
  })

  test('tolerates a missing row element when re-parenting', () => {
    buildRow(1)
    const children = buildChildren('1')
    const { tree } = buildRow(2, { container: children, level: 2, parentId: '1' })
    const session = makeSession(tree, { currentRowElement: null })
    levelUp(session)
    expect(session.parentInput.value).toBe('')
  })
})
