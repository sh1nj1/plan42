/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

// The real inline editor is a JSX module (untransformed in Jest), so it is
// stubbed. Everything else — the delete/archive button handlers, the empty
// state bookkeeping — is the real module.
const createInlineEditorMock = jest.fn()
const destroyMock = jest.fn()
const archiveMock = jest.fn()
const unarchiveMock = jest.fn()

jest.unstable_mockModule('../lexical_inline_editor', () => ({
  createInlineEditor: createInlineEditorMock,
}))
jest.unstable_mockModule('../../lib/api/creatives', () => ({
  default: {
    save: jest.fn(() => Promise.resolve({ ok: true })),
    get: jest.fn(() => Promise.resolve({})),
    children: jest.fn(() => Promise.resolve([])),
    destroy: destroyMock,
    archive: archiveMock,
    unarchive: unarchiveMock,
  },
}))
jest.unstable_mockModule('../../lib/utils/dialog', () => ({
  alertDialog: jest.fn(() => Promise.resolve()),
  confirmDialog: jest.fn(() => Promise.resolve(true)),
  promptDialog: jest.fn(() => Promise.resolve(null)),
}))

const { confirmDialog } = await import('../../lib/utils/dialog')

const { initializeCreativeRowEditor } = await import('../creative_row_editor')
const {
  buildEditorDom, defineTreeRowStub, renderEmptyState, appendExistingRow, flush,
} = await import('./support/inline_editor_dom')

// A workspace that loaded with rows has no placeholder left inside #creatives —
// the tree render wiped it. All that survives is the pristine copy in the
// server-rendered <template>, which restoreTreeEmptyState() clones. Set that up
// and then clear the container, so only the template is available.
//
// The label is deliberately not English: markup assembled inside the module
// rather than cloned from the server's template would fail this assertion.
function installTemplateOnly() {
  renderEmptyState()
  const template = document.getElementById('creatives-empty-state-template')
  template.innerHTML =
    '<div data-creatives-empty-state><div class="creative-empty-state">' +
    '<button type="button" class="new-root-creative-btn">추가</button></div></div>'
  document.getElementById('creatives').innerHTML = ''
}

// Stands in for the connected creatives--tree controller so the root-level refetch
// can be observed. Resolved through window.Stimulus on each call, as the archive
// handler does.
function stubTreeController() {
  const calls = { load: 0, requestReload: 0 }
  const controller = {
    load() { calls.load += 1 },
    requestReload() { calls.requestReload += 1 },
  }
  window.Stimulus = {
    getControllerForElementAndIdentifier: (element, identifier) => (
      element === document.getElementById('creatives') && identifier === 'creatives--tree' ? controller : null
    ),
  }
  return calls
}

// The children container for `parentId`, plus the `has-children` flag the server
// puts on the row itself. TreeBuilder emits both together: the flag records that
// children exist, the container is where they render.
function childrenContainerFor(parentId) {
  const rowComponent = document.getElementById(`creative-${parentId}`).closest('creative-tree-row')
  rowComponent.hasChildren = true
  rowComponent.setAttribute('has-children', '')

  let children = document.getElementById(`creative-children-${parentId}`)
  if (!children) {
    children = document.createElement('div')
    children.className = 'creative-children'
    children.id = `creative-children-${parentId}`
    children.dataset.expanded = 'true'
    children.dataset.loaded = 'true'
    document.getElementById(`creative-${parentId}`).appendChild(children)
  }
  return children
}

// A child row nested under `parentId`, in the children container the delete path
// inspects.
function appendChildRow(parentId, childId) {
  return appendExistingRow(childId, childrenContainerFor(parentId))
}

// What TreeBuilder#children_container_payload emits for a row whose children have
// never been expanded: `has-children` on the row, but a container with
// `loaded: false` and no rows inside it yet.
function appendCollapsedChildren(parentId) {
  const children = childrenContainerFor(parentId)
  children.dataset.expanded = 'false'
  children.dataset.loaded = 'false'
  children.dataset.loadUrl = `/creatives/${parentId}/children`
  children.style.display = 'none'
  return children
}

async function openEditorOn(tree) {
  document.dispatchEvent(new CustomEvent('creative-edit-click', { detail: { treeElement: tree } }))
  await flush()
}

describe('empty state after the last creative is removed', () => {
  beforeAll(() => {
    defineTreeRowStub()
    createInlineEditorMock.mockImplementation(() => ({
      destroy: jest.fn(),
      load: jest.fn(),
      focus: jest.fn(),
      reset: jest.fn(),
      getDeletedAttachments: jest.fn(() => []),
    }))
  })

  beforeEach(() => {
    document.body.innerHTML = '<div id="creatives"></div><div id="center-frame"></div>'
    delete window.Stimulus
    destroyMock.mockReset()
    destroyMock.mockImplementation(() => Promise.resolve({ ok: true }))
    archiveMock.mockReset()
    archiveMock.mockImplementation(() => Promise.resolve({ ok: true }))
    unarchiveMock.mockReset()
    unarchiveMock.mockImplementation(() => Promise.resolve({ ok: true }))
    buildEditorDom(document.getElementById('center-frame'))
    initializeCreativeRowEditor()
    document.getElementById('metadata-popup').style.display = 'none'
  })

  test.each([false, true])('link removal preserves origin child IDs (withChildren=%s)', async (withChildren) => {
    renderEmptyState()
    const calls = stubTreeController()
    const { tree, rowComponent } = appendExistingRow(42)
    rowComponent.dataset.originId = '100'
    appendChildRow(42, 43)
    appendChildRow(43, 44)
    const destroyed = jest.fn()
    document.addEventListener('creative-destroyed', destroyed, { once: true })

    await openEditorOn(tree)
    document.getElementById(withChildren ? 'inline-delete-with-children' : 'inline-delete').click()
    await flush()

    expect(destroyMock).toHaveBeenCalledWith('42', false)
    expect(destroyed).toHaveBeenCalledTimes(1)
    expect(destroyed.mock.calls[0][0].detail.creativeIds).toEqual(['42'])
    expect(calls.requestReload).toBe(0)
  })

  test('link menu uses localized removal wording and resets for a regular creative', async () => {
    const button = document.getElementById('inline-delete')
    Object.assign(button.dataset, {
      removeLinkLabel: '링크 제거', removeLinkConfirm: '링크를 제거하시겠습니까?',
      deleteLabel: '이 글만 삭제', deleteConfirm: '이 글을 삭제하시겠습니까?',
    })
    const { tree, rowComponent } = appendExistingRow(42)
    rowComponent.dataset.originId = '100'
    const regular = appendExistingRow(45)
    await openEditorOn(tree)

    expect(button.textContent).toBe('링크 제거')
    expect(button.title).toBe('링크 제거')
    expect(document.getElementById('inline-delete-with-children').hidden).toBe(true)
    button.click()
    await flush()
    expect(confirmDialog).toHaveBeenCalledWith('링크를 제거하시겠습니까?', { danger: true })

    await openEditorOn(regular.tree)
    expect(button.textContent).toBe('이 글만 삭제')
    expect(button.dataset.confirm).toBe('이 글을 삭제하시겠습니까?')
    expect(document.getElementById('inline-delete-with-children').hidden).toBe(false)
  })

  const respondWithDestroyedIds = (ids) => destroyMock.mockImplementation(() => Promise.resolve({ ok: true,
    headers: { get: (name) => (name === 'X-Destroyed-Creative-Ids' ? ids : null) } }))

  test('regular recursive deletion announces the descendants the server destroyed', async () => {
    respondWithDestroyedIds('42,43,44')
    const { tree } = appendExistingRow(42)
    appendChildRow(42, 43)
    appendChildRow(43, 44)
    const destroyed = jest.fn()
    document.addEventListener('creative-destroyed', destroyed, { once: true })
    await openEditorOn(tree)
    document.getElementById('inline-delete-with-children').click()
    await flush()
    expect(destroyMock).toHaveBeenCalledWith('42', true)
    expect(destroyed.mock.calls[0][0].detail.creativeIds).toEqual(['42', '43', '44'])
  })

  // DestroyService never cascades through a link shell into its origin, so the
  // origin children displayed under the shell survive and must not be announced.
  test('recursive deletion through an expanded link shell announces only server-confirmed ids', async () => {
    respondWithDestroyedIds('42,43')
    const { tree } = appendExistingRow(42)
    appendChildRow(42, 43)
    appendChildRow(43, 200)
    const destroyed = jest.fn()
    document.addEventListener('creative-destroyed', destroyed, { once: true })
    await openEditorOn(tree)
    document.getElementById('inline-delete-with-children').click()
    await flush()
    expect(destroyed.mock.calls[0][0].detail).toEqual({ creativeIds: ['42', '43'], removesSubtree: true })
  })

  test('an unconfirmed recursive deletion announces only the clicked creative', async () => {
    const { tree } = appendExistingRow(42)
    appendChildRow(42, 43)
    const destroyed = jest.fn()
    document.addEventListener('creative-destroyed', destroyed, { once: true })
    await openEditorOn(tree)
    document.getElementById('inline-delete-with-children').click()
    await flush()
    expect(destroyed.mock.calls[0][0].detail).toEqual({ creativeIds: ['42'], removesSubtree: false })
  })

  test('restores the hidden card when the first creative is deleted again', async () => {
    // The card is still in #creatives, hidden by the inline-create flow that
    // produced this creative in the first place.
    const emptyState = renderEmptyState()
    emptyState.style.display = 'none'
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    expect(destroyMock).toHaveBeenCalledWith('42', false)
    expect(document.querySelectorAll('#creatives creative-tree-row')).toHaveLength(0)
    expect(emptyState.style.display).toBe('')
  })

  test('restores the hidden card when the last creative is archived', async () => {
    const emptyState = renderEmptyState()
    emptyState.style.display = 'none'
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    document.getElementById('inline-archive').click()
    await flush()

    expect(archiveMock).toHaveBeenCalledWith('42')
    expect(document.querySelectorAll('#creatives creative-tree-row')).toHaveLength(0)
    expect(emptyState.style.display).toBe('')
  })

  test('clones the server-rendered template when no card is left in the DOM', async () => {
    installTemplateOnly()
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    const restored = document.querySelector('#creatives .creative-empty-state')
    expect(restored).not.toBeNull()
    expect(restored.querySelector('.new-root-creative-btn').textContent).toBe('추가')
  })

  test('leaves the tree alone while other rows remain', async () => {
    installTemplateOnly()
    const { tree } = appendExistingRow(42)
    appendExistingRow(43)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    expect(document.querySelectorAll('#creatives creative-tree-row')).toHaveLength(1)
    expect(document.querySelector('#creatives .creative-empty-state')).toBeNull()
  })

  test('does not re-render the empty state when the archive request fails', async () => {
    installTemplateOnly()
    archiveMock.mockImplementation(() => Promise.resolve({ ok: false, status: 500 }))
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    document.getElementById('inline-archive').click()
    await flush()

    // The row is still there, so there is nothing to replace it with.
    expect(document.querySelectorAll('#creatives creative-tree-row')).toHaveLength(1)
    expect(document.querySelector('#creatives .creative-empty-state')).toBeNull()
  })

  test('closes the editor when the deleted row was the last one', async () => {
    // move(1) has no row to move to here, so it used to leave currentTree on the
    // row being detached with the template still displayed. Hold the element:
    // removeTreeElement() takes the row away with the template inside it, so
    // getElementById would stop finding it either way.
    renderEmptyState()
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    const editor = document.getElementById('inline-edit-form')
    expect(editor.style.display).toBe('block')

    document.getElementById('inline-delete').click()
    await flush()

    expect(document.querySelectorAll('#creatives creative-tree-row')).toHaveLength(0)
    expect(editor.style.display).toBe('none')
  })

  test('the restored Add button creates a row on the first click after a delete', async () => {
    // The symptom of leaving the editor open on the deleted row: the delegated
    // handler reads a displayed template as "close the open editor", so the first
    // click on the restored CTA did nothing but flush a save for a creative that
    // no longer exists.
    renderEmptyState()
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    document.querySelector('#creatives .new-root-creative-btn').click()
    await flush()

    expect(document.querySelectorAll('#creatives creative-tree-row')).toHaveLength(1)
  })

  test('refetches the root tree when "delete only this" promotes children to the root', async () => {
    // DestroyService#reparent_children moves the children up to the deleted
    // creative's parent — the root here, since this row is top level. The only
    // copy of them in the DOM is inside the children container the delete path
    // drops, so without a refetch the tree would show the "no creatives yet" card
    // while the server still holds the promoted rows.
    renderEmptyState()
    const calls = stubTreeController()
    const { tree } = appendExistingRow(42)
    appendChildRow(42, 43)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    expect(destroyMock).toHaveBeenCalledWith('42', false)
    // requestReload(), not load(): move(1) has just put the editor on the next
    // row, so an unconditional re-render would detach it mid-edit.
    expect(calls.requestReload).toBe(1)
    expect(calls.load).toBe(0)
  })

  test('refetches the root tree when the promoted children were never expanded', async () => {
    // A collapsed row still gets a children container, but TreeBuilder marks it
    // `loaded: false` and leaves it empty — the children only arrive when the user
    // expands it. The relationship is recorded on the row's `has-children` flag
    // instead, so that is what the delete path has to consult. Looking for a
    // rendered `creative-tree-row` sees nothing here and would skip the refetch,
    // leaving the actionable empty card over children the server just promoted.
    renderEmptyState()
    const calls = stubTreeController()
    const { tree } = appendExistingRow(42)
    appendCollapsedChildren(42)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    expect(destroyMock).toHaveBeenCalledWith('42', false)
    expect(calls.requestReload).toBe(1)
    expect(calls.load).toBe(0)
  })

  test('does not refetch when the deleted row has no children to promote', async () => {
    renderEmptyState()
    const calls = stubTreeController()
    const { tree } = appendExistingRow(42)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    expect(calls.requestReload).toBe(0)
  })

  test('does not refetch when "delete with children" removes them too', async () => {
    // Nothing is promoted in this case: the children are gone from the server.
    renderEmptyState()
    const calls = stubTreeController()
    const { tree } = appendExistingRow(42)
    appendChildRow(42, 43)

    await openEditorOn(tree)
    document.getElementById('inline-delete-with-children').click()
    await flush()

    expect(destroyMock).toHaveBeenCalledWith('42', true)
    expect(calls.requestReload).toBe(0)
  })

  test('does not refetch when "delete with children" removes collapsed children', async () => {
    // Same as above, but reached through the `has-children` flag rather than
    // rendered rows: the flag must not pull the refetch into a branch that has
    // nothing to preserve.
    renderEmptyState()
    const calls = stubTreeController()
    const { tree } = appendExistingRow(42)
    appendCollapsedChildren(42)

    await openEditorOn(tree)
    document.getElementById('inline-delete-with-children').click()
    await flush()

    expect(destroyMock).toHaveBeenCalledWith('42', true)
    expect(calls.requestReload).toBe(0)
  })

  // The workspace sidebar drops the node in place only when nothing under it
  // survives; promoted children still need its refetch.
  test.each([
    ['a childless row deleted alone', { button: 'inline-delete' }, true],
    ['a row deleted with its children', { button: 'inline-delete-with-children', child: true }, true],
    ['a row deleted with collapsed children', { button: 'inline-delete-with-children', collapsed: true }, true],
    ['a link shell', { button: 'inline-delete', child: true, link: true }, true],
    ['a row whose rendered children are promoted', { button: 'inline-delete', child: true }, false],
    ['a row whose collapsed children are promoted', { button: 'inline-delete', collapsed: true }, false],
    ['a delete the server did not confirm', { button: 'inline-delete', unconfirmed: true }, false],
  ])('flags the destruction of %s as removesSubtree=%s', async (_label, setup, expected) => {
    const serverIds = setup.unconfirmed ? null : '42,77'
    destroyMock.mockImplementation(() => Promise.resolve({ ok: true,
      headers: { get: (name) => (name === 'X-Destroyed-Creative-Ids' ? serverIds : null) } }))
    renderEmptyState()
    stubTreeController()
    const { tree, rowComponent } = appendExistingRow(42)
    if (setup.link) rowComponent.dataset.originId = '100'
    if (setup.child) appendChildRow(42, 43)
    if (setup.collapsed) appendCollapsedChildren(42)
    const destroyed = jest.fn()
    document.addEventListener('creative-destroyed', destroyed, { once: true })

    await openEditorOn(tree)
    document.getElementById(setup.button).click()
    await flush()

    expect(destroyed).toHaveBeenCalledTimes(1)
    expect(destroyed.mock.calls[0][0].detail.removesSubtree).toBe(expected)
    // Links the server removed elsewhere in the tree are dropped too.
    expect(destroyed.mock.calls[0][0].detail.creativeIds.includes('77')).toBe(!setup.unconfirmed)
  })

  test('keeps the editor open on the next row when one remains', async () => {
    renderEmptyState()
    const { tree } = appendExistingRow(42)
    appendExistingRow(43)

    await openEditorOn(tree)
    document.getElementById('inline-delete').click()
    await flush()

    // move(1) had somewhere to go, so the editor follows it rather than closing.
    expect(document.getElementById('inline-edit-form').style.display).toBe('block')
  })
})
