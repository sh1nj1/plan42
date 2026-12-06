/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

const browse = jest.fn()
const search = jest.fn()
const createFromTitle = jest.fn()

jest.unstable_mockModule('../../lib/api/creatives', () => ({
  default: { browse, search, createFromTitle },
  browse,
  search,
  createFromTitle,
}))

const { Application } = await import('@hotwired/stimulus')
const LinkCreativeController = (await import('../link_creative_controller')).default

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

const installController = async () => {
  document.body.innerHTML = `
    <div id="link-creative-modal" class="common-popup" style="display:none;" data-controller="link-creative"
         data-link-creative-loading-text="Loading…"
         data-link-creative-no-results-text="No results"
         data-link-creative-empty-text="Empty"
         data-link-creative-expand-text="Expand"
         data-link-creative-create-text="Create “%{query}”"
         data-link-creative-creating-text="Creating…"
         data-link-creative-create-failed-text="Create failed">
      <button type="button" class="popup-close-btn" data-link-creative-target="close">&times;</button>
      <input type="text" data-link-creative-target="input">
      <ul class="common-popup-list link-creative-list" data-popup-list data-link-creative-target="list"></ul>
    </div>`

  const application = Application.start()
  application.register('link-creative', LinkCreativeController)
  await flush() // Stimulus connects asynchronously
  const element = document.getElementById('link-creative-modal')
  const controller = application.getControllerForElementAndIdentifier(element, 'link-creative')
  return { application, element, controller }
}

const rect = { left: 0, top: 0, bottom: 0, right: 0, width: 0, height: 0 }

describe('LinkCreativeController picker', () => {
  beforeAll(() => {
    // jsdom does not implement scrollIntoView (used when highlighting a node).
    window.HTMLElement.prototype.scrollIntoView = jest.fn()
    // jsdom does not compute layout, so offsetParent is null for every element;
    // the picker's _visibleRows() filters on it. Treat any attached element as
    // visible so keyboard navigation over the rendered rows is exercisable.
    Object.defineProperty(window.HTMLElement.prototype, 'offsetParent', {
      configurable: true,
      get() {
        return this.parentNode
      },
    })
  })

  afterEach(() => {
    document.body.innerHTML = ''
    jest.clearAllMocks()
  })

  test('renders a browsable tree on open with toggles for nodes that have children', async () => {
    browse.mockResolvedValue([
      { id: 1, description: 'Root A', progress: 0, has_children: true },
      { id: 2, description: 'Root B', progress: 0, has_children: false },
    ])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    expect(browse).toHaveBeenCalledWith(null)
    const items = document.querySelectorAll('.link-tree-item')
    expect(items).toHaveLength(2)
    // First node is expandable, second is a leaf
    expect(items[0].querySelector('.link-tree-toggle:not(.link-tree-toggle-empty)')).not.toBeNull()
    expect(items[1].querySelector('.link-tree-toggle-empty')).not.toBeNull()
    expect(items[0].querySelector('.link-tree-label').textContent).toBe('Root A')

    application.stop()
  })

  test('renders the loading and empty labels as text', async () => {
    browse
      .mockResolvedValueOnce([{ id: 1, description: 'Root A', progress: 0, has_children: true }])
      .mockResolvedValueOnce([])

    const { application, element, controller } = await installController()
    element.dataset.linkCreativeLoadingText = 'Loading "A & B"'
    element.dataset.linkCreativeEmptyText = 'No items for "A < B"'
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    element.querySelector('.link-tree-toggle:not(.link-tree-toggle-empty)').click()
    expect(element.querySelector('.link-tree-loading').textContent).toBe(element.dataset.linkCreativeLoadingText)
    await flush()
    expect(element.querySelector('.link-tree-empty').textContent).toBe(element.dataset.linkCreativeEmptyText)

    application.stop()
  })

  test('expands a node lazily, loading its children on toggle click', async () => {
    browse
      .mockResolvedValueOnce([{ id: 1, description: 'Root A', progress: 0, has_children: true }])
      .mockResolvedValueOnce([{ id: 5, description: 'Child', progress: 0, has_children: false }])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    const toggle = document.querySelector('.link-tree-toggle:not(.link-tree-toggle-empty)')
    // Collapsed toggle renders the same SVG chevron as the main creative tree.
    expect(toggle.querySelector('svg')).not.toBeNull()
    expect(toggle.textContent).toBe('')

    toggle.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await flush()

    expect(browse).toHaveBeenLastCalledWith('1')
    const child = document.querySelector('.link-tree-children .link-tree-item .link-tree-label')
    expect(child.textContent).toBe('Child')
    // Expanded toggle still renders an SVG chevron (icon swapped, not text).
    expect(toggle.querySelector('svg')).not.toBeNull()

    application.stop()
  })

  test('does not search below the 2-character threshold', async () => {
    browse.mockResolvedValue([])
    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    controller.inputTarget.value = 'a'
    controller.search()
    await flush()

    expect(search).not.toHaveBeenCalled()

    application.stop()
  })

  test('renders flat results with a clickable breadcrumb at >= 2 characters', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([
      {
        id: 9,
        description: 'Deep Leaf',
        progress: 0,
        path: [
          { id: 1, description: 'Root' },
          { id: 3, description: 'Mid' },
        ],
      },
    ])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    controller.inputTarget.value = 'lea'
    controller.search()
    await flush()

    expect(search).toHaveBeenCalledWith('lea', { simple: true })
    const result = document.querySelector('.link-result-item')
    expect(result.querySelector('.link-result-label').textContent).toBe('Deep Leaf')
    const crumbs = result.querySelectorAll('.link-crumb')
    expect(Array.from(crumbs).map((c) => c.textContent)).toEqual(['Root', 'Mid'])

    application.stop()
  })

  test.each([
    ['root shell', { 9: [900] }],
    ['nested shell with another ancestor shell', { 1: [50, 100], 9: [60, 70, 900] }],
  ])('search selects the %s placement only in destination mode', async (_label, revealPath) => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([{
      id: 9, description: 'Shared destination', progress: 0,
      path: [{ id: 1, description: 'Shared root' }], reveal_path: revealPath,
    }])
    const { application, controller } = await installController()
    const onSelect = jest.fn()
    try {
      controller.open(rect, onSelect, jest.fn(), { selectOrigin: false })
      await flush()
      controller.inputTarget.value = 'shared'
      controller.search()
      await flush()
      document.querySelector('.link-result-item').click()
      expect(onSelect).toHaveBeenLastCalledWith({ id: 900, label: 'Shared destination' })

      // Reopening the same picker for ordinary linking resets destination mode.
      controller.open(rect, onSelect, jest.fn())
      await flush()
      controller.inputTarget.value = 'shared'
      controller.search()
      await flush()
      controller.inputTarget.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
      expect(onSelect).toHaveBeenLastCalledWith({ id: 9, label: 'Shared destination' })
      expect(onSelect).toHaveBeenCalledTimes(2)
    } finally {
      controller.close()
      application.stop()
    }
  })

  test.each([
    ['no linked placement', undefined],
    ['ancestor placement only', { 1: [50, 100] }],
    ['empty placement path', { 9: [] }],
    ['invalid placement path', { 9: 900 }],
  ])('destination search retains the hit id with %s', async (_label, revealPath) => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([{
      id: 9, description: 'Descendant destination', progress: 0,
      path: [{ id: 1, description: 'Shared root' }], reveal_path: revealPath,
    }])
    const { application, controller } = await installController()
    const onSelect = jest.fn()
    try {
      controller.open(rect, onSelect, jest.fn(), { selectOrigin: false })
      await flush()
      controller.inputTarget.value = 'descendant'
      controller.search()
      await flush()
      controller.inputTarget.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
      expect(onSelect).toHaveBeenCalledWith({ id: 9, label: 'Descendant destination' })
    } finally {
      controller.close()
      application.stop()
    }
  })

  test('creates a creative from a non-matching query when creation is enabled', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([])
    createFromTitle.mockResolvedValue({ id: 23 })
    const onSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn(), { allowCreate: true })
    await flush()

    controller.inputTarget.value = 'Missing page'
    controller.search()
    await flush()

    const createItem = document.querySelector('.link-create-item')
    expect(createItem.textContent).toBe('Create “Missing page”')
    createItem.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await flush()

    expect(createFromTitle).toHaveBeenCalledWith('Missing page')
    expect(onSelect).toHaveBeenCalledWith({ id: 23, label: 'Missing page' })
    application.stop()
  })

  test('does not offer creation for an exact case-insensitive match', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([{ id: 9, description: 'Existing Page', path: [] }])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn(), { allowCreate: true })
    await flush()

    controller.inputTarget.value = 'existing page'
    controller.search()
    await flush()

    expect(document.querySelector('.link-create-item')).toBeNull()
    application.stop()
  })

  test('keeps creation disabled for existing picker consumers', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    controller.inputTarget.value = 'Missing page'
    controller.search()
    await flush()

    expect(document.querySelector('.link-create-item')).toBeNull()
    expect(document.querySelector('.link-popup-message').textContent).toBe('No results')
    application.stop()
  })

  test('shows the localized failure message when creation fails', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([])
    createFromTitle.mockRejectedValue(new Error('network down'))

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn(), { allowCreate: true })
    await flush()

    controller.inputTarget.value = 'Missing page'
    controller.search()
    await flush()
    document.querySelector('.link-create-item').click()
    await flush()

    expect(document.querySelector('.link-popup-message').textContent).toBe('Create failed')
    application.stop()
  })

  test('ignores a stale creation response after the picker is reopened', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([])
    let resolveCreation
    createFromTitle.mockReturnValue(new Promise((resolve) => {
      resolveCreation = resolve
    }))
    const firstOnSelect = jest.fn()
    const secondOnSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, firstOnSelect, jest.fn(), { allowCreate: true })
    await flush()
    controller.inputTarget.value = 'First page'
    controller.search()
    await flush()
    document.querySelector('.link-create-item').click()

    controller.close()
    controller.open(rect, secondOnSelect, jest.fn(), { allowCreate: true })
    await flush()
    resolveCreation({ id: 23 })
    await flush()

    expect(firstOnSelect).not.toHaveBeenCalled()
    expect(secondOnSelect).not.toHaveBeenCalled()
    expect(controller.popup.isOpen()).toBe(true)
    application.stop()
  })

  test('masks restricted ancestors in the breadcrumb and keeps them non-clickable', async () => {
    browse.mockResolvedValue([])
    search.mockResolvedValue([
      {
        id: 9,
        description: 'Deep Leaf',
        progress: 0,
        path: [
          { id: 1, description: null, restricted: true },
          { id: 3, description: 'Mid' },
        ],
      },
    ])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    controller.inputTarget.value = 'lea'
    controller.search()
    await flush()

    const restricted = document.querySelector('.link-crumb-restricted')
    expect(restricted).not.toBeNull()
    expect(restricted.tagName).toBe('SPAN') // not a button -> not clickable
    expect(restricted.textContent).toBe('…')

    application.stop()
  })

  test('localizes the expand toggle aria-label from the data attribute', async () => {
    browse.mockResolvedValue([{ id: 1, description: 'Root A', progress: 0, has_children: true }])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush()

    const toggle = document.querySelector('.link-tree-toggle:not(.link-tree-toggle-empty)')
    expect(toggle.getAttribute('aria-label')).toBe('Expand')

    application.stop()
  })

  test('breadcrumb maps an origin id back to its linked shell root and expands it', async () => {
    // Root browse returns a linked shell (id 100) whose effective origin is 1.
    browse
      .mockResolvedValueOnce([
        { id: 100, description: 'Shared', progress: 0, has_children: true, origin_id: 1 },
      ])
      // Expanding the shell loads the origin's real children (id 3).
      .mockResolvedValueOnce([{ id: 3, description: 'Mid', progress: 0, has_children: false }])
    // Search match's breadcrumb carries origin ids (root crumb id 1 == shell origin).
    search.mockResolvedValue([
      {
        id: 9,
        description: 'Deep Leaf',
        progress: 0,
        path: [
          { id: 1, description: 'Shared' },
          { id: 3, description: 'Mid' },
        ],
      },
    ])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush() // caches root nodes (the shell)

    controller.inputTarget.value = 'lea'
    controller.search()
    await flush()

    // Click the second crumb (Mid): chain = [origin id 1], target = 3.
    const crumbs = document.querySelectorAll('.link-crumb')
    crumbs[1].dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await flush()
    await flush()

    // The shell (id 100) must have been expanded via its origin id (1), not skipped.
    expect(browse).toHaveBeenLastCalledWith('100')
    const mid = document.querySelector('.link-tree-children .link-tree-item[data-id="3"]')
    expect(mid).not.toBeNull()

    application.stop()
  })

  test('reveal_path expands local folders to reach a nested linked shell', async () => {
    // The shell is nested under the user's own (collapsed) folder, so root
    // browse returns only that folder — not the shell.
    browse
      .mockResolvedValueOnce([
        { id: 50, description: 'Local Folder', progress: 0, has_children: true },
      ])
      // Expanding the local folder reveals the shell (id 100, origin 1).
      .mockResolvedValueOnce([
        { id: 100, description: 'Shared', progress: 0, has_children: true, origin_id: 1 },
      ])
      // Expanding the shell loads the origin's real children (id 3).
      .mockResolvedValueOnce([{ id: 3, description: 'Mid', progress: 0, has_children: false }])
    // Origin-space breadcrumb (ids 1,3) plus the user-local reveal path to the shell.
    search.mockResolvedValue([
      {
        id: 9,
        description: 'Deep Leaf',
        progress: 0,
        // Keyed by origin ancestor: origin 1's shell is reached via [50, 100].
        reveal_path: { 1: [50, 100] },
        path: [
          { id: 1, description: 'Shared' },
          { id: 3, description: 'Mid' },
        ],
      },
    ])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush() // caches root nodes (the local folder)

    controller.inputTarget.value = 'lea'
    controller.search()
    await flush()

    // Click the second crumb (Mid): anchor at origin 1 -> chain = [50, 100], target = 3.
    const crumbs = document.querySelectorAll('.link-crumb')
    crumbs[1].dispatchEvent(new MouseEvent('click', { bubbles: true }))
    for (let i = 0; i < 5; i++) await flush()

    // Local folder (50) and shell (100) were both expanded to surface the hit.
    expect(browse).toHaveBeenCalledWith('50')
    expect(browse).toHaveBeenCalledWith('100')
    const mid = document.querySelector('.link-tree-children .link-tree-item[data-id="3"]')
    expect(mid).not.toBeNull()

    application.stop()
  })

  test('a higher ancestor crumb resolves through its own shell, not the deepest one', async () => {
    // The user holds a shell for both origin 1 (under folder 50) and origin 3
    // (under folder 60). Root browse returns both local folders.
    browse
      .mockResolvedValueOnce([
        { id: 50, description: 'Folder A', progress: 0, has_children: true },
        { id: 60, description: 'Folder D', progress: 0, has_children: true },
      ])
      // Expanding folder A (50) reveals origin 1's shell (id 100).
      .mockResolvedValueOnce([
        { id: 100, description: 'Ancestor', progress: 0, has_children: true, origin_id: 1 },
      ])
      // Expanding that shell loads origin 1's children.
      .mockResolvedValueOnce([{ id: 3, description: 'Descendant', progress: 0, has_children: false }])
    // Per-origin reveal map: each origin ancestor maps to its own shell path.
    search.mockResolvedValue([
      {
        id: 9,
        description: 'Deep Leaf',
        progress: 0,
        reveal_path: { 1: [50, 100], 3: [60, 200] },
        path: [
          { id: 1, description: 'Ancestor' },
          { id: 3, description: 'Descendant' },
        ],
      },
    ])

    const { application, controller } = await installController()
    controller.open(rect, jest.fn(), jest.fn())
    await flush() // caches root nodes (both local folders)

    controller.inputTarget.value = 'lea'
    controller.search()
    await flush()

    // Click the FIRST crumb (Ancestor, id 1): must anchor at origin 1's shell
    // (folder 50 -> shell 100), NOT the deeper origin 3 shell (folder 60).
    const crumbs = document.querySelectorAll('.link-crumb')
    crumbs[0].dispatchEvent(new MouseEvent('click', { bubbles: true }))
    for (let i = 0; i < 5; i++) await flush()

    expect(browse).toHaveBeenCalledWith('50')
    expect(browse).toHaveBeenCalledWith('100')
    expect(browse).not.toHaveBeenCalledWith('60')
    expect(browse).not.toHaveBeenCalledWith('200')

    application.stop()
  })

  test('selecting a tree row invokes the callback with id and label', async () => {
    browse.mockResolvedValue([{ id: 7, description: 'Pick Me', progress: 0, has_children: false }])
    const onSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn())
    await flush()

    document.querySelector('.link-tree-row').dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await flush()

    expect(onSelect).toHaveBeenCalledWith({ id: 7, label: 'Pick Me' })

    application.stop()
  })

  test('placement selection preserves a linked shell id and resets for link consumers', async () => {
    browse.mockResolvedValue([
      { id: 100, description: 'Shared', has_children: false, origin_id: 1 },
    ])
    const onSelect = jest.fn()
    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn(), { selectOrigin: false })
    await flush()
    document.querySelector('.link-tree-row').click()
    expect(onSelect).toHaveBeenLastCalledWith({ id: 100, label: 'Shared' })
    controller.open(rect, onSelect, jest.fn())
    await flush()
    document.querySelector('.link-tree-row').click()
    expect(onSelect).toHaveBeenLastCalledWith({ id: 1, label: 'Shared' })
    application.stop()
  })

  test('selecting a linked shell row emits the effective origin id', async () => {
    // Shell row (id 100) whose effective origin is 1; selecting it must hand the
    // origin id to consumers so a new link is based on the real shared creative,
    // not the user's shell (which would corrupt the permission base).
    browse.mockResolvedValue([
      { id: 100, description: 'Shared', progress: 0, has_children: false, origin_id: 1 },
    ])
    const onSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn())
    await flush()

    document.querySelector('.link-tree-row').dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await flush()

    expect(onSelect).toHaveBeenCalledWith({ id: 1, label: 'Shared' })

    application.stop()
  })

  test('Tab in the initial browse state moves focus instead of linking the first row', async () => {
    // Empty input => browse: the first root is auto-highlighted but unchosen.
    // Tab (leaving the search field) must not link it; focus moves normally.
    browse.mockResolvedValue([{ id: 7, description: 'Pick Me', progress: 0, has_children: false }])
    const onSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn())
    await flush()

    const tab = new KeyboardEvent('keydown', { key: 'Tab', cancelable: true, bubbles: true })
    controller.inputTarget.dispatchEvent(tab)
    await flush()

    expect(onSelect).not.toHaveBeenCalled()
    expect(tab.defaultPrevented).toBe(false)

    application.stop()
  })

  test('Tab selects the highlighted row after the user navigates the tree', async () => {
    browse.mockResolvedValue([
      { id: 7, description: 'Pick Me', progress: 0, has_children: false },
      { id: 8, description: 'Second', progress: 0, has_children: false },
    ])
    const onSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn())
    await flush()

    // Explicit navigation: move the active row down to the second node.
    controller.inputTarget.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'ArrowDown', cancelable: true, bubbles: true }),
    )
    const tab = new KeyboardEvent('keydown', { key: 'Tab', cancelable: true, bubbles: true })
    controller.inputTarget.dispatchEvent(tab)
    await flush()

    expect(onSelect).toHaveBeenCalledWith({ id: 8, label: 'Second' })
    expect(tab.defaultPrevented).toBe(true)

    application.stop()
  })

  test('Tab selects the top search result without prior navigation', async () => {
    // A typed query is an explicit choice context, so Tab selects the top result.
    browse.mockResolvedValue([])
    search.mockResolvedValue([{ id: 9, description: 'Found', progress: 0, path: [] }])
    const onSelect = jest.fn()

    const { application, controller } = await installController()
    controller.open(rect, onSelect, jest.fn())
    await flush()

    controller.inputTarget.value = 'fo'
    controller.search()
    await flush()

    const tab = new KeyboardEvent('keydown', { key: 'Tab', cancelable: true, bubbles: true })
    controller.inputTarget.dispatchEvent(tab)
    await flush()

    expect(onSelect).toHaveBeenCalledWith({ id: 9, label: 'Found' })
    expect(tab.defaultPrevented).toBe(true)

    application.stop()
  })

  // The popup is placed one frame after open(), while the list is still the
  // "Loading…" placeholder. Anchored to a caret in a bottom-pinned composer,
  // that measurement is what left only one tree row visible, so every render
  // that resizes the list has to ask the popup to place itself again.
  describe('re-placing the popup as its content changes', () => {
    const openWithSpy = async () => {
      const installed = await installController()
      const reposition = jest.spyOn(installed.controller.popup, 'reposition')
      return { ...installed, reposition }
    }

    test('re-places after the browse tree renders', async () => {
      browse.mockResolvedValue([{ id: 1, description: 'Root', progress: 0, has_children: false }])

      const { application, controller, reposition } = await openWithSpy()
      controller.open(rect, jest.fn(), jest.fn())
      await flush()

      expect(document.querySelectorAll('.link-tree-item')).toHaveLength(1)
      expect(reposition).toHaveBeenCalled()

      application.stop()
    })

    test('re-places after the loading and empty placeholders render', async () => {
      browse.mockResolvedValue([])

      const { application, controller, reposition } = await openWithSpy()
      controller.open(rect, jest.fn(), jest.fn())
      await flush()

      // "Loading…" then "Empty" — two renders, both resizing the list.
      expect(document.querySelector('.link-popup-message').textContent).toBe('Empty')
      expect(reposition.mock.calls.length).toBeGreaterThanOrEqual(2)

      application.stop()
    })

    test('re-places after search results render', async () => {
      browse.mockResolvedValue([])
      search.mockResolvedValue([{ id: 9, description: 'Found', progress: 0, path: [] }])

      const { application, controller, reposition } = await openWithSpy()
      controller.open(rect, jest.fn(), jest.fn())
      await flush()
      reposition.mockClear()

      controller.inputTarget.value = 'fo'
      controller.search()
      await flush()

      expect(document.querySelectorAll('.link-result-item')).toHaveLength(1)
      expect(reposition).toHaveBeenCalled()

      application.stop()
    })

    test('re-places when a node is expanded, re-expanded from cache, and collapsed', async () => {
      browse.mockImplementation((parentId) => {
        if (parentId === null) {
          return Promise.resolve([{ id: 1, description: 'Root', progress: 0, has_children: true }])
        }
        return Promise.resolve([{ id: 2, description: 'Child', progress: 0, has_children: false }])
      })

      const { application, controller, reposition } = await openWithSpy()
      controller.open(rect, jest.fn(), jest.fn())
      await flush()

      const item = document.querySelector('.link-tree-item[data-id="1"]')

      reposition.mockClear()
      await controller._expandNode(item)
      await flush()
      expect(document.querySelectorAll('.link-tree-item[data-id="2"]')).toHaveLength(1)
      expect(reposition).toHaveBeenCalled()

      // Collapsing removes the children from the flow.
      reposition.mockClear()
      controller._collapseNode(item)
      expect(reposition).toHaveBeenCalled()

      // Re-expanding serves the already-loaded children without a fetch.
      reposition.mockClear()
      await controller._expandNode(item)
      expect(reposition).toHaveBeenCalled()

      application.stop()
    })

    test('re-places when an expanded node turns out to have no children', async () => {
      browse.mockImplementation((parentId) =>
        Promise.resolve(
          parentId === null
            ? [{ id: 1, description: 'Root', progress: 0, has_children: true }]
            : [],
        ),
      )

      const { application, controller, reposition } = await openWithSpy()
      controller.open(rect, jest.fn(), jest.fn())
      await flush()

      const item = document.querySelector('.link-tree-item[data-id="1"]')
      reposition.mockClear()
      await controller._expandNode(item)
      await flush()

      expect(item.querySelector('.link-tree-empty').textContent).toBe('Empty')
      expect(reposition).toHaveBeenCalled()

      application.stop()
    })

    test('re-places when loading a node\'s children fails', async () => {
      browse.mockImplementation((parentId) => {
        if (parentId === null) {
          return Promise.resolve([{ id: 1, description: 'Root', progress: 0, has_children: true }])
        }
        return Promise.reject(new Error('boom'))
      })

      const { application, controller, reposition } = await openWithSpy()
      controller.open(rect, jest.fn(), jest.fn())
      await flush()

      const item = document.querySelector('.link-tree-item[data-id="1"]')
      reposition.mockClear()
      await controller._expandNode(item)
      await flush()

      // The failed load is retryable and the placeholder row is gone, so the
      // popup is a different size than it was mid-fetch.
      expect(item.dataset.loaded).toBe('0')
      expect(reposition).toHaveBeenCalled()

      application.stop()
    })
  })
})

describe('destination picker cancellation callbacks', () => {
  test.each(['close', 'Escape', 'outside', 'touch'])('%s closes and calls back exactly once', async method => {
    browse.mockResolvedValue([])
    const { application, controller, element } = await installController()
    const onClose = jest.fn()
    const onSelect = jest.fn()
    controller.open(rect, onSelect, onClose, { allowCreate: false })
    await new Promise(resolve => requestAnimationFrame(() => setTimeout(resolve, 0)))
    if (method === 'close') controller.closeTarget.click()
    if (method === 'Escape') controller.inputTarget.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    if (method === 'outside') document.body.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))
    if (method === 'touch') document.body.dispatchEvent(new Event('touchstart', { bubbles: true }))
    expect(element.style.display).toBe('none')
    expect(onClose).toHaveBeenCalledTimes(1)
    expect(onSelect).not.toHaveBeenCalled()
    controller.close()
    expect(onClose).toHaveBeenCalledTimes(1)
    application.stop()
    document.body.innerHTML = ''
  })
})
