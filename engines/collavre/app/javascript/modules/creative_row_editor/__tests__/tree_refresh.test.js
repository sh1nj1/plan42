/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const creativesApi = { get: jest.fn(), loadChildren: jest.fn() }
const renderCreativeTree = jest.fn()
const dispatchCreativeTreeUpdated = jest.fn()
const rowRefreshGuard = jest.fn()
const updateRowFromData = jest.fn()

jest.unstable_mockModule('../../../lib/api/creatives', () => ({ default: creativesApi }))
jest.unstable_mockModule('../../../creatives/tree_renderer', () => ({ renderCreativeTree, dispatchCreativeTreeUpdated }))
jest.unstable_mockModule('../../queued_creative_row', () => ({ rowRefreshGuard }))
jest.unstable_mockModule('../../creative_inline_payload', () => ({ updateRowFromData }))

const {
  hideRow, showRow, attachTemplate, refreshRow, refreshChildren, updateParentChildrenState,
  hasNextTree, creativeTreeController, reloadCreativeTree, holdCreativeTreeReload,
} = await import('../tree_refresh')

function buildRow(id, container = document.getElementById('creatives')) {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('creative-id', String(id))
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  tree.id = `creative-${id}`
  tree.dataset.id = String(id)
  const rowEl = document.createElement('div')
  rowEl.className = 'creative-row'
  tree.appendChild(rowEl)
  row.appendChild(tree)
  container.appendChild(row)
  return { row, tree, rowEl }
}

const flushPromises = () => new Promise((resolve) => setTimeout(resolve, 0))

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div>'
  jest.clearAllMocks()
  delete window.Stimulus
})

describe('hideRow / showRow', () => {
  test('toggles the rendered row display', () => {
    const { tree, rowEl } = buildRow(1)
    hideRow(tree)
    expect(rowEl.style.display).toBe('none')
    showRow(tree)
    expect(rowEl.style.display).toBe('')
  })

  test('are no-ops on a tree without a rendered row', () => {
    const tree = document.createElement('div')
    expect(() => { hideRow(tree); showRow(tree) }).not.toThrow()
  })
})

describe('attachTemplate', () => {
  test('does nothing without a tree', () => {
    const template = document.createElement('div')
    attachTemplate(template, null)
    expect(template.parentNode).toBeNull()
  })

  test('inserts before a direct children container', () => {
    const { tree } = buildRow(1)
    const children = document.createElement('div')
    children.className = 'creative-children'
    tree.appendChild(children)
    const template = document.createElement('div')
    attachTemplate(template, tree)
    expect(template.nextSibling).toBe(children)
  })

  test('appends when the children container is not a direct child', () => {
    const { tree } = buildRow(1)
    const wrapper = document.createElement('div')
    const nested = document.createElement('div')
    nested.className = 'creative-children'
    wrapper.appendChild(nested)
    tree.appendChild(wrapper)
    const template = document.createElement('div')
    attachTemplate(template, tree)
    expect(tree.lastChild).toBe(template)
  })
})

describe('refreshRow', () => {
  test('skips missing trees, rows without an id and rows with a save state', () => {
    refreshRow(null)
    refreshRow(document.createElement('div'))
    const { tree } = buildRow(2)
    tree.dataset.saveState = 'pending'
    refreshRow(tree)
    expect(creativesApi.get).not.toHaveBeenCalled()
  })

  test('applies the fetched data while the guard says the row is current', async () => {
    const { tree, row } = buildRow(3)
    rowRefreshGuard.mockReturnValue(() => true)
    creativesApi.get.mockResolvedValue({ id: 3 })
    refreshRow(tree)
    await flushPromises()
    expect(creativesApi.get).toHaveBeenCalledWith('3')
    expect(updateRowFromData).toHaveBeenCalledWith(row, { id: 3 })
  })

  test('drops the fetched data when the row changed meanwhile', async () => {
    const { tree } = buildRow(4)
    rowRefreshGuard.mockReturnValue(() => false)
    creativesApi.get.mockResolvedValue({ id: 4 })
    refreshRow(tree)
    await flushPromises()
    expect(updateRowFromData).not.toHaveBeenCalled()
  })
})

describe('refreshChildren', () => {
  test('resolves without a request when there is no children container', async () => {
    const { tree } = buildRow(1)
    await expect(refreshChildren(tree)).resolves.toBeUndefined()
    expect(creativesApi.loadChildren).not.toHaveBeenCalled()
  })

  test('resolves without a request when the container has no load url', async () => {
    const { tree } = buildRow(1)
    const children = document.createElement('div')
    children.className = 'creative-children'
    tree.appendChild(children)
    await refreshChildren(tree)
    expect(creativesApi.loadChildren).not.toHaveBeenCalled()
  })

  test('renders the loaded children and marks the container loaded', async () => {
    const { tree } = buildRow(1)
    const children = document.createElement('div')
    children.className = 'creative-children'
    children.dataset.loadUrl = '/creatives/1/children'
    tree.appendChild(children)
    const nodes = [{ id: 5 }]
    creativesApi.loadChildren.mockResolvedValue({ creatives: nodes })
    await refreshChildren(tree)
    expect(creativesApi.loadChildren).toHaveBeenCalledWith('/creatives/1/children')
    expect(renderCreativeTree).toHaveBeenCalledWith(children, nodes, { replace: false })
    expect(children.dataset.loaded).toBe('true')
    expect(dispatchCreativeTreeUpdated).toHaveBeenCalledWith(children)
  })

  test('renders an empty list when the response carries no creatives array', async () => {
    const { tree } = buildRow(1)
    const children = document.createElement('div')
    children.className = 'creative-children'
    children.dataset.loadUrl = '/x'
    tree.appendChild(children)
    creativesApi.loadChildren.mockResolvedValue(null)
    await refreshChildren(tree)
    expect(renderCreativeTree).toHaveBeenCalledWith(children, [], { replace: false })
  })
})

describe('updateParentChildrenState', () => {
  test('ignores a missing id, a missing tree and a tree without a row element', () => {
    updateParentChildrenState('')
    updateParentChildrenState('404')
    const bare = document.createElement('div')
    bare.id = 'creative-9'
    document.body.appendChild(bare)
    expect(() => updateParentChildrenState('9')).not.toThrow()
    expect(bare.hasAttribute('has-children')).toBe(false)
  })

  test('flags the parent and expands its container when a child row remains', () => {
    const { row } = buildRow(1)
    row.requestUpdate = jest.fn()
    const children = document.createElement('div')
    children.className = 'creative-children'
    children.id = 'creative-children-1'
    children.style.display = 'none'
    document.getElementById('creatives').appendChild(children)
    buildRow(2, children)
    updateParentChildrenState('1')
    expect(row.hasAttribute('has-children')).toBe(true)
    expect(row.hasChildren).toBe(true)
    expect(children.style.display).toBe('')
    expect(children.dataset.expanded).toBe('true')
    expect(row.requestUpdate).toHaveBeenCalled()
  })

  test('clears the flag and hides an emptied container', () => {
    const { row } = buildRow(1)
    row.setAttribute('has-children', '')
    const children = document.createElement('div')
    children.className = 'creative-children'
    children.id = 'creative-children-1'
    document.getElementById('creatives').appendChild(children)
    updateParentChildrenState('1')
    expect(row.hasAttribute('has-children')).toBe(false)
    expect(row.hasChildren).toBe(false)
    expect(children.style.display).toBe('none')
  })

  test('clears the flag when there is no container at all', () => {
    const { row } = buildRow(1)
    row.setAttribute('has-children', '')
    updateParentChildrenState('1')
    expect(row.hasAttribute('has-children')).toBe(false)
  })
})

describe('hasNextTree', () => {
  test('answers whether a tree follows the given one', () => {
    const a = buildRow(1).tree
    const b = buildRow(2).tree
    expect(hasNextTree(a)).toBe(true)
    expect(hasNextTree(b)).toBe(false)
    expect(hasNextTree(document.createElement('div'))).toBe(false)
  })
})

describe('tree controller access', () => {
  test('returns null without a #creatives container or Stimulus', () => {
    expect(creativeTreeController()).toBeNull()
    document.body.innerHTML = ''
    window.Stimulus = { getControllerForElementAndIdentifier: jest.fn() }
    expect(creativeTreeController()).toBeNull()
    expect(window.Stimulus.getControllerForElementAndIdentifier).not.toHaveBeenCalled()
  })

  test('looks the controller up on #creatives', () => {
    const controller = { requestReload: jest.fn() }
    window.Stimulus = { getControllerForElementAndIdentifier: jest.fn(() => controller) }
    expect(creativeTreeController()).toBe(controller)
    expect(window.Stimulus.getControllerForElementAndIdentifier)
      .toHaveBeenCalledWith(document.getElementById('creatives'), 'creatives--tree')
  })

  test('reloadCreativeTree returns false without a reloadable controller', () => {
    expect(reloadCreativeTree()).toBe(false)
    window.Stimulus = { getControllerForElementAndIdentifier: () => ({}) }
    expect(reloadCreativeTree()).toBe(false)
  })

  test('reloadCreativeTree requests a reload', () => {
    const controller = { requestReload: jest.fn() }
    window.Stimulus = { getControllerForElementAndIdentifier: () => controller }
    expect(reloadCreativeTree()).toBe(true)
    expect(controller.requestReload).toHaveBeenCalledTimes(1)
  })

  test('holdCreativeTreeReload is a no-op release without hold support', () => {
    window.Stimulus = { getControllerForElementAndIdentifier: () => ({ beginReloadHold: jest.fn() }) }
    const release = holdCreativeTreeReload()
    expect(() => release()).not.toThrow()
  })

  test('holdCreativeTreeReload begins a hold and releases it once', () => {
    const controller = { beginReloadHold: jest.fn(), endReloadHold: jest.fn() }
    window.Stimulus = { getControllerForElementAndIdentifier: () => controller }
    const release = holdCreativeTreeReload()
    expect(controller.beginReloadHold).toHaveBeenCalledTimes(1)
    expect(controller.endReloadHold).not.toHaveBeenCalled()
    release()
    expect(controller.endReloadHold).toHaveBeenCalledTimes(1)
  })
})
