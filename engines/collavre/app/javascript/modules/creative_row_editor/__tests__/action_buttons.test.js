/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const listAllTreeNodesMock = jest.fn(() => [])
const findPreviousTreeMock = jest.fn(() => null)
const treeContainerElementMock = jest.fn(() => null)

jest.unstable_mockModule('../../creative_tree_dom', () => ({
  listAllTreeNodes: listAllTreeNodesMock,
  findPreviousTree: findPreviousTreeMock,
  treeContainerElement: treeContainerElementMock,
}))

const { updateActionButtonStates } = await import('../action_buttons')

const BUTTONS = [
  'upBtn', 'downBtn', 'levelDownBtn', 'levelUpBtn', 'archiveBtn', 'deletePopupToggle',
  'deleteBtn', 'deleteWithChildrenBtn', 'linkBtn', 'unlinkBtn', 'unconvertBtn', 'addBtn', 'closeBtn',
]

function tree(id, parentId) {
  const el = document.createElement('div')
  el.className = 'creative-tree'
  if (id) el.dataset.id = id
  if (parentId !== undefined) el.dataset.parentId = parentId
  return el
}

function buildSession({ creativeId = '', currentTree = null, withButtons = true } = {}) {
  const form = document.createElement('form')
  if (creativeId) form.dataset.creativeId = creativeId
  const parentInput = document.createElement('input')
  const session = { form, parentInput, currentTree, uploadsPending: false, originalOriginId: '' }
  BUTTONS.forEach((name) => { session[name] = withButtons ? document.createElement('button') : null })
  return session
}

beforeEach(() => {
  document.body.innerHTML = ''
  listAllTreeNodesMock.mockReset().mockReturnValue([])
  findPreviousTreeMock.mockReset().mockReturnValue(null)
  treeContainerElementMock.mockReset().mockReturnValue(null)
})

test('with no open row every button is disabled', () => {
  const session = buildSession()
  updateActionButtonStates(session)
  BUTTONS.forEach((name) => expect([name, session[name].disabled]).toEqual([name, true]))
  expect(listAllTreeNodesMock).not.toHaveBeenCalled()
  expect(session.archiveBtn.textContent).toBe('Archive')
})

test('tolerates a session without any toolbar buttons', () => {
  const session = buildSession({ withButtons: false, currentTree: tree('1') })
  expect(() => updateActionButtonStates(session)).not.toThrow()
})

describe('move buttons', () => {
  test('first row can move down only', () => {
    const a = tree('1'), b = tree('2')
    listAllTreeNodesMock.mockReturnValue([a, b])
    const session = buildSession({ currentTree: a })
    updateActionButtonStates(session)
    expect(session.upBtn.disabled).toBe(true)
    expect(session.downBtn.disabled).toBe(false)
  })

  test('last row can move up only', () => {
    const a = tree('1'), b = tree('2')
    listAllTreeNodesMock.mockReturnValue([a, b])
    const session = buildSession({ currentTree: b })
    updateActionButtonStates(session)
    expect(session.upBtn.disabled).toBe(false)
    expect(session.downBtn.disabled).toBe(true)
  })

  test('a row missing from the tree list cannot move', () => {
    listAllTreeNodesMock.mockReturnValue([tree('1'), tree('2')])
    const session = buildSession({ currentTree: tree('9') })
    updateActionButtonStates(session)
    expect(session.upBtn.disabled).toBe(true)
    expect(session.downBtn.disabled).toBe(true)
    expect(session.addBtn.disabled).toBe(false)
    expect(session.closeBtn.disabled).toBe(false)
  })
})

describe('level buttons', () => {
  test('level down is allowed under a previous sibling', () => {
    const current = tree('2', '')
    findPreviousTreeMock.mockReturnValue(tree('1', ''))
    const session = buildSession({ currentTree: current })
    updateActionButtonStates(session)
    expect(findPreviousTreeMock).toHaveBeenCalledWith(current)
    expect(session.levelDownBtn.disabled).toBe(false)
  })

  test('level down is blocked when the previous row is already the parent', () => {
    findPreviousTreeMock.mockReturnValue(tree('1'))
    const session = buildSession({ currentTree: tree('2', '1') })
    updateActionButtonStates(session)
    expect(session.levelDownBtn.disabled).toBe(true)
  })

  test('level down is blocked when the previous row has no id yet', () => {
    findPreviousTreeMock.mockReturnValue(tree(''))
    const session = buildSession({ currentTree: tree('2') })
    updateActionButtonStates(session)
    expect(session.levelDownBtn.disabled).toBe(true)
  })

  test('level down is blocked when the previous row has no dataset', () => {
    findPreviousTreeMock.mockReturnValue({})
    const session = buildSession({ currentTree: tree('2') })
    updateActionButtonStates(session)
    expect(session.levelDownBtn.disabled).toBe(true)
  })

  test('level up needs a parent row in the document with a container', () => {
    const parent = tree('1')
    parent.id = 'creative-1'
    document.body.appendChild(parent)
    treeContainerElementMock.mockReturnValue(document.body)
    const session = buildSession({ currentTree: tree('2', '1') })
    updateActionButtonStates(session)
    expect(treeContainerElementMock).toHaveBeenCalledWith(parent)
    expect(session.levelUpBtn.disabled).toBe(false)
  })

  test('level up is blocked when the parent has no container', () => {
    const parent = tree('1')
    parent.id = 'creative-1'
    document.body.appendChild(parent)
    const session = buildSession({ currentTree: tree('2', '1') })
    updateActionButtonStates(session)
    expect(session.levelUpBtn.disabled).toBe(true)
  })

  test('level up is blocked when the parent row is not in the document', () => {
    const session = buildSession({ currentTree: tree('2', '1') })
    updateActionButtonStates(session)
    expect(treeContainerElementMock).not.toHaveBeenCalled()
    expect(session.levelUpBtn.disabled).toBe(true)
  })

  test('a root row cannot level up', () => {
    const session = buildSession({ currentTree: tree('2', '') })
    updateActionButtonStates(session)
    expect(session.levelUpBtn.disabled).toBe(true)
  })
})

describe('removal and archive buttons', () => {
  test('enabled for a persisted creative; label from data-archive-label', () => {
    document.body.innerHTML = '<creative-tree-row creative-id="5"></creative-tree-row>'
    const session = buildSession({ creativeId: '5', currentTree: tree('5') })
    session.archiveBtn.dataset.archiveLabel = 'Stash'
    updateActionButtonStates(session)
    expect(session.deletePopupToggle.disabled).toBe(false)
    expect(session.archiveBtn.disabled).toBe(false)
    expect(session.archiveBtn.textContent).toBe('Stash')
    expect(session.deleteBtn.disabled).toBe(false)
    expect(session.deleteWithChildrenBtn.disabled).toBe(false)
    expect(session.deleteWithChildrenBtn.hidden).toBe(false)
  })

  test('an archived row shows the restore label', () => {
    document.body.innerHTML = '<creative-tree-row creative-id="5" archived></creative-tree-row>'
    const session = buildSession({ creativeId: '5', currentTree: tree('5') })
    updateActionButtonStates(session)
    expect(session.archiveBtn.textContent).toBe('Restore')
    session.archiveBtn.dataset.restoreLabel = 'Bring back'
    updateActionButtonStates(session)
    expect(session.archiveBtn.textContent).toBe('Bring back')
  })

  test('a link row hides delete-with-children', () => {
    const session = buildSession({ creativeId: '5', currentTree: tree('5') })
    session.originalOriginId = '77'
    session.deleteBtn.dataset.removeLinkLabel = 'Remove link'
    updateActionButtonStates(session)
    expect(session.deleteWithChildrenBtn.hidden).toBe(true)
    expect(session.deleteBtn.textContent).toBe('Remove link')
  })
})

describe('link buttons', () => {
  test('visible link buttons follow the creative id; unconvert needs a parent', () => {
    const session = buildSession({ creativeId: '5', currentTree: tree('5') })
    updateActionButtonStates(session)
    expect(session.linkBtn.disabled).toBe(false)
    expect(session.unlinkBtn.disabled).toBe(false)
    expect(session.unconvertBtn.disabled).toBe(true)

    session.parentInput.value = '3'
    updateActionButtonStates(session)
    expect(session.unconvertBtn.disabled).toBe(false)
  })

  test('hidden link buttons stay disabled', () => {
    const session = buildSession({ creativeId: '5', currentTree: tree('5') })
    session.parentInput.value = '3'
    session.linkBtn.style.display = 'none'
    session.unlinkBtn.style.display = 'none'
    session.unconvertBtn.style.display = 'none'
    updateActionButtonStates(session)
    expect(session.linkBtn.disabled).toBe(true)
    expect(session.unlinkBtn.disabled).toBe(true)
    expect(session.unconvertBtn.disabled).toBe(true)
  })
})

test('close stays disabled while uploads are pending', () => {
  const session = buildSession({ creativeId: '5', currentTree: tree('5') })
  session.uploadsPending = true
  updateActionButtonStates(session)
  expect(session.closeBtn.disabled).toBe(true)
  expect(session.addBtn.disabled).toBe(false)
})

test('a form without a dataset reads as having no creative id', () => {
  const session = buildSession({ creativeId: '5', currentTree: tree('5') })
  session.form = {}
  updateActionButtonStates(session)
  expect(session.deleteBtn.disabled).toBe(true)
})
