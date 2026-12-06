/**
 * @jest-environment jsdom
 */

// The right-hand creative tree moves the row before the server has agreed to
// anything, so every non-success outcome has to put the DOM back. That recovery
// is adapter work — `move_command.js` stays DOM-free — and this file pins the
// seam between the two.
import { jest } from '@jest/globals'
const refreshMovedBranchProgress = jest.fn()
const branchShownElsewhere = jest.fn(() => false)
jest.unstable_mockModule('../../row_progress', () => ({ branchShownElsewhere, refreshMovedBranchProgress }))
const {
  createMoveContext,
  applyMove,
  revertMove,
  renderCommittedMove,
  runMoveWithDomRecovery,
} = await import('../operations')
const { createMoveCommand, InvalidMoveCommandError } = await import('../move_command')

function mountTree() {
  document.body.innerHTML = `
    <div id="creatives">
      <creative-tree-row creative-id="3" parent-id="1" level="2">
        <div class="creative-tree" id="creative-3" data-id="3" data-level="2"></div>
      </creative-tree-row>
      <creative-tree-row creative-id="9" parent-id="1" level="2">
        <div class="creative-tree" id="creative-9" data-id="9" data-level="2"></div>
      </creative-tree-row>
    </div>
  `

  return {
    draggedRow: document.querySelector('creative-tree-row[creative-id="3"]'),
    targetRow: document.querySelector('creative-tree-row[creative-id="9"]'),
  }
}

// Drops row 3 onto row 9 as a child, exactly as the drop handler does, and
// hands back what the adapter needs to undo it.
function optimisticallyDropAsChild() {
  const { draggedRow, targetRow } = mountTree()
  const draggedState = { row: draggedRow, parentId: '1', level: 2, isRoot: false }
  const moveContext = createMoveContext(draggedState, targetRow, null)
  const { newParentId } = applyMove({
    direction: 'child',
    targetRow,
    draggedState,
    draggedChildren: null,
    moveContext,
  })

  return { draggedRow, targetRow, moveContext, newParentId }
}

function childrenContainer() {
  return document.getElementById('creative-children-9')
}

function topLevelRowIds() {
  return Array.from(document.querySelectorAll('#creatives > creative-tree-row'))
    .map((row) => row.getAttribute('creative-id'))
}

const COMMAND = () => createMoveCommand({ ids: ['3'], targetId: '9', direction: 'child' })

afterEach(() => {
  document.body.innerHTML = ''
  refreshMovedBranchProgress.mockClear()
})

// No refetch follows a move the list keeps as rendered, so the roll-up of the
// branch it left and the one it joined has to be refreshed with it.
test('an accepted in-place move refreshes the progress of both branches', async () => {
  const { moveContext, newParentId } = optimisticallyDropAsChild()

  await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    execute: jest.fn().mockResolvedValue({ status: 'success', ok: true }),
  })

  expect(refreshMovedBranchProgress).toHaveBeenCalledTimes(1)
  expect(refreshMovedBranchProgress).toHaveBeenCalledWith('1', '9')
})

test.each([
  ['a move the list will refetch anyway', { rendered: false }, 'success'],
  ['a move with no optimistic DOM', null, 'success'],
  ['a rejected move', { rendered: true }, 'failure'],
])('%s leaves branch progress alone', async (_name, overrides, status) => {
  const { moveContext, newParentId } = optimisticallyDropAsChild()

  await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext: overrides && Object.assign(moveContext, overrides),
    attemptedParentId: newParentId,
    execute: jest.fn().mockResolvedValue({ status, ok: status === 'success' }),
  })

  expect(refreshMovedBranchProgress).not.toHaveBeenCalled()
})

// `rendered` lets the tree skip its refetch after the drop. A row dropped into a
// branch whose children were never fetched is the only one on screen there, so
// that move must not claim the tree is up to date.
test.each([
  ['beside a row', 'up', () => {}, true],
  ['into a row with no children', 'child', () => {}, true],
  ['into a loaded branch', 'child', (target) => {
    target.setAttribute('has-children', '')
    target.insertAdjacentHTML('afterend', '<div class="creative-children" id="creative-children-9" data-loaded="true"></div>')
  }, true],
  ['into a branch that was never loaded', 'child', (target) => {
    target.setAttribute('has-children', '')
    target.insertAdjacentHTML('afterend', '<div class="creative-children" id="creative-children-9" data-loaded="false"></div>')
  }, false],
  ['into a branch with no container yet', 'child', (target) => target.setAttribute('has-children', ''), false],
])('a move %s records whether the tree is left up to date', (_name, direction, arrange, rendered) => {
  const { draggedRow, targetRow } = mountTree()
  arrange(targetRow)
  const draggedState = { row: draggedRow, parentId: '1', level: 2, isRoot: false }
  const moveContext = createMoveContext(draggedState, targetRow, null)

  applyMove({ direction, targetRow, draggedState, draggedChildren: null, moveContext })

  expect(moveContext.rendered).toBe(rendered)
})

// A branch drawn a second time (a linked placement) changes in rows the move
// does not touch, whichever side of the move it is on.
test.each([
  ['out of a branch shown elsewhere', 'up', '3'],
  ['beside a row in a branch shown elsewhere', 'up', '1'],
  ['into a row shown elsewhere', 'child', '9'],
])('a move %s does not claim the tree is up to date', (_name, direction, elsewhere) => {
  const { draggedRow, targetRow } = mountTree()
  branchShownElsewhere.mockImplementation((id) => id === elsewhere)
  const draggedState = { row: draggedRow, parentId: '1', level: 2, isRoot: false }
  const moveContext = createMoveContext(draggedState, targetRow, null)

  applyMove({ direction, targetRow, draggedState, draggedChildren: null, moveContext })
  branchShownElsewhere.mockImplementation(() => false)

  expect(moveContext.rendered).toBe(false)
})

// The children of a collapsed branch are fetched later, at the level its load
// URL names, so a move to another depth has to rewrite that URL too.
test('a move to another depth carries the lazy-load level of every branch below it', () => {
  const { draggedRow, targetRow } = mountTree()
  draggedRow.insertAdjacentHTML('afterend', `
    <div class="creative-children" id="creative-children-3" data-level="3" data-loaded="true" data-load-url="/creatives/3/children?level=3&select_mode=0">
      <creative-tree-row creative-id="4" parent-id="3" level="3"></creative-tree-row>
      <div class="creative-children" id="creative-children-4" data-loaded="false" data-load-url="/creatives/4/children?select_mode=0&level=4"></div>
      <creative-tree-row creative-id="5" parent-id="3" level="3"></creative-tree-row>
      <div class="creative-children" id="creative-children-5"></div>
    </div>`)
  const draggedChildren = document.getElementById('creative-children-3')
  const draggedState = { row: draggedRow, parentId: '1', level: 2, isRoot: false }
  const moveContext = createMoveContext(draggedState, targetRow, draggedChildren)

  const { newParentId } = applyMove({ direction: 'child', targetRow, draggedState, draggedChildren, moveContext })

  expect(moveContext.rendered).toBe(true)
  expect(draggedChildren.dataset.level).toBe('4')
  expect(draggedChildren.dataset.loadUrl).toBe('/creatives/3/children?level=4&select_mode=0')
  expect(document.getElementById('creative-children-4').dataset.loadUrl).toBe('/creatives/4/children?select_mode=0&level=5')
  expect(document.getElementById('creative-children-4').dataset.level).toBeUndefined()
  expect(document.getElementById('creative-children-5').dataset.loadUrl).toBeUndefined()

  revertMove(moveContext, newParentId)

  expect(draggedChildren.dataset.level).toBe('3')
  expect(draggedChildren.dataset.loadUrl).toBe('/creatives/3/children?level=3&select_mode=0')
  expect(document.getElementById('creative-children-4').dataset.loadUrl).toBe('/creatives/4/children?select_mode=0&level=4')
})

test('an accepted move leaves the optimistic DOM exactly where the drop put it', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const execute = jest.fn().mockResolvedValue({ status: 'success', ok: true })

  const result = await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    execute,
  })

  expect(result.status).toBe('success')
  expect(childrenContainer().contains(draggedRow)).toBe(true)
  expect(draggedRow.getAttribute('parent-id')).toBe('9')
})

test('a rejected move puts the row back under its original parent', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const execute = jest.fn().mockResolvedValue({ status: 'failure', ok: false })

  await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    execute,
  })

  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
  expect(draggedRow.getAttribute('level')).toBe('2')
  // ensureChildrenContainer created it for the optimistic drop; the undo takes
  // it away again so row 9 does not keep a phantom expand arrow.
  expect(childrenContainer()).toBeNull()
  expect(document.querySelector('creative-tree-row[creative-id="9"]').hasAttribute('has-children'))
    .toBe(false)
})

test('a transport failure recovers the DOM just like a rejection', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const execute = jest.fn().mockResolvedValue({
    status: 'failure',
    ok: false,
    failures: [{ id: '3', reason: 'network_error' }],
  })

  await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    execute,
  })

  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
})

test('a partial result recovers the DOM — half a move is not a move', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const execute = jest.fn().mockResolvedValue({ status: 'partial', ok: false })

  await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    execute,
  })

  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
})

test('a failure without an optimistic context is reported without touching the DOM', async () => {
  mountTree()
  const execute = jest.fn().mockResolvedValue({ status: 'partial', ok: false })

  const result = await runMoveWithDomRecovery({
    command: createMoveCommand({ ids: ['3'], targetId: '9', direction: 'child', mode: 'link' }),
    execute,
  })

  expect(result.status).toBe('partial')
  expect(topLevelRowIds()).toEqual(['3', '9'])
})

test('an invalid command recovers the DOM and surfaces the error', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()

  await expect(runMoveWithDomRecovery({
    command: { ids: [], targetId: '9', direction: 'child' },
    moveContext,
    attemptedParentId: newParentId,
  })).rejects.toThrow(InvalidMoveCommandError)

  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
})

test('the command reaches the server through the injected api', async () => {
  const { moveContext, newParentId } = optimisticallyDropAsChild()
  const sendNewOrder = jest.fn().mockResolvedValue({ ok: true, status: 200 })

  const result = await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    api: { sendNewOrder },
  })

  expect(sendNewOrder).toHaveBeenCalledWith({ draggedId: '3', targetId: '9', direction: 'child' })
  expect(result.status).toBe('success')
})

test('the real reorder path reverts the DOM on a 403', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const sendNewOrder = jest.fn().mockResolvedValue({ ok: false, status: 403 })

  const result = await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    api: { sendNewOrder },
  })

  expect(result.failures[0].reason).toBe('permission_denied')
  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
})

test('a command runner that throws synchronously still triggers recovery', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const execute = jest.fn(() => { throw new Error('boom') })

  await expect(runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    execute,
  })).rejects.toThrow('boom')

  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
})

test('a move swallowed by the login redirect reverts the optimistic DOM', async () => {
  const { draggedRow, moveContext, newParentId } = optimisticallyDropAsChild()
  const sendNewOrder = jest.fn().mockResolvedValue({ ok: true, status: 200, redirected: true })

  const result = await runMoveWithDomRecovery({
    command: COMMAND(),
    moveContext,
    attemptedParentId: newParentId,
    api: { sendNewOrder },
  })

  expect(result.failures[0].reason).toBe('authentication_required')
  expect(topLevelRowIds()).toEqual(['3', '9'])
  expect(draggedRow.getAttribute('parent-id')).toBe('1')
})

test('an omitted move intent rejects without changing the existing tree', async () => {
  mountTree()
  const before = document.getElementById('creatives').innerHTML

  await expect(runMoveWithDomRecovery()).rejects.toThrow(InvalidMoveCommandError)

  expect(document.getElementById('creatives').innerHTML).toBe(before)
})

test('moving the open creative leaves its rendered children in place', () => {
  const { draggedRow } = mountTree()
  document.getElementById('creatives').dataset.loaded = 'true'
  document.body.insertAdjacentHTML('afterbegin', '<creative-tree-row creative-id="1" is-title></creative-tree-row>')

  expect(renderCommittedMove('1', '99', 'child')).toBe(true)
  expect(document.querySelector('creative-tree-row[creative-id="3"]')).toBe(draggedRow)
})

test('a visible menu move reuses the moved row and refreshes branch progress', () => {
  const { draggedRow } = mountTree()
  document.getElementById('creatives').dataset.loaded = 'true'

  expect(renderCommittedMove('3', '9', 'child')).toBe(true)
  expect(childrenContainer().firstElementChild).toBe(draggedRow)
  expect(refreshMovedBranchProgress).toHaveBeenCalledWith('1', '9')
})

test.each(['unloaded tree', 'filtered tree', 'unloaded destination', 'off-screen destination', 'linked source branch'])(
  'a menu move in a %s leaves reconciliation to the server',
  (reason) => {
    const { draggedRow, targetRow } = mountTree()
    const tree = document.getElementById('creatives')
    tree.dataset.loaded = String(reason !== 'unloaded tree')
    if (reason === 'filtered tree') tree.setAttribute('data-creatives--tree-url-value', '/creatives?search=test')
    if (reason === 'unloaded destination') targetRow.setAttribute('has-children', '')
    if (reason === 'off-screen destination') targetRow.remove()
    if (reason === 'linked source branch') branchShownElsewhere.mockImplementationOnce(() => true)

    expect(renderCommittedMove('3', '9', 'child')).toBe(false)
    expect(draggedRow.parentElement).toBe(tree)
    expect(refreshMovedBranchProgress).not.toHaveBeenCalled()
  }
)
