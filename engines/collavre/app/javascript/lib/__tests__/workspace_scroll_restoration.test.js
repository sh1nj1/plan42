/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'
import {
  RESTORE_TIMEOUT_MS,
  createWorkspaceScrollRestoration,
  startWorkspaceScrollRestoration,
  workspaceScrollContainer,
  workspaceScrollRestoration
} from '../workspace_scroll_restoration'

describe('workspace_scroll_restoration', () => {
  test('starts a restoration on import', () => {
    expect(workspaceScrollRestoration.positions).toBeInstanceOf(Map)
    // Detach the import-time instance so it cannot affect the tests below.
    workspaceScrollRestoration.stop()
  })

  let currentId
  let timers
  let restoration

  // jsdom has no layout, so model the browser clamping scrollTop to the
  // scrollable height of whatever content `main` currently holds.
  const clampScrollTop = (element, main) => {
    let top = 0
    Object.defineProperty(element, 'scrollTop', {
      configurable: true,
      get: () => top,
      set: (value) => { top = Math.max(0, Math.min(value, main.querySelectorAll('.row').length * 50 - 500)) }
    })
  }
  // jsdom has no document.scrollingElement; stand in for the window scroller.
  let windowScroller
  const renderShell = ({ rows = 100 } = {}) => {
    document.body.innerHTML = '<div class="creative-workspace-shell"><main></main></div>'
    const main = workspaceScrollContainer()
    clampScrollTop(main, main)
    windowScroller = document.createElement('html')
    clampScrollTop(windowScroller, main)
    Object.defineProperty(document, 'scrollingElement', { configurable: true, get: () => windowScroller })
    addRows(main, rows)
    return main
  }
  const scrollWindowTo = (top) => {
    windowScroller.scrollTop = top
    document.dispatchEvent(new Event('scroll'))
  }
  const addRows = (main, count) => {
    for (let i = 0; i < count; i += 1) main.insertAdjacentHTML('beforeend', '<div class="row"></div>')
  }
  const mutationsFlushed = () => new Promise((resolve) => setTimeout(resolve, 0))
  const dispatch = (type, detail) => document.dispatchEvent(new CustomEvent(type, { detail }))
  const scrollTo = (main, top) => {
    main.scrollTop = top
    main.dispatchEvent(new Event('scroll'))
  }
  const leaveAndComeBack = (main) => {
    scrollTo(main, 2000)
    dispatch('turbo:before-visit')
    currentId = 'item'
    dispatch('turbo:visit', { action: 'advance' })
    dispatch('turbo:load')
    currentId = 'list'
    dispatch('turbo:visit', { action: 'restore' })
  }

  beforeEach(() => {
    currentId = 'list'
    timers = []
    restoration = createWorkspaceScrollRestoration({
      restorationId: () => currentId,
      setTimer: (callback, delay) => timers.push({ callback, delay }) - 1,
      clearTimer: (index) => { timers[index] = null }
    })
    restoration.start()
  })

  afterEach(() => {
    restoration.stop()
    document.body.innerHTML = ''
    delete document.scrollingElement
  })

  test('restores main scrollTop after a restore visit renders a fresh body', () => {
    leaveAndComeBack(renderShell())

    const restored = renderShell()
    dispatch('turbo:render')
    expect(restored.scrollTop).toBe(2000)

    restored.scrollTop = 0
    dispatch('turbo:load')
    expect(restored.scrollTop).toBe(2000)
  })

  test('restores the window scroll on narrow screens once late rows arrive', async () => {
    renderShell()
    scrollWindowTo(1800)
    expect(restoration.positions.get('list')).toEqual({ main: 0, window: 1800 })
    dispatch('turbo:before-visit')
    currentId = 'item'
    dispatch('turbo:visit', { action: 'advance' })
    dispatch('turbo:load')
    currentId = 'list'
    dispatch('turbo:visit', { action: 'restore' })

    // Uncached Back: Turbo's own window restore is clamped by the loading tree.
    const restored = renderShell({ rows: 0 })
    dispatch('turbo:render')
    dispatch('turbo:load')
    expect(windowScroller.scrollTop).toBe(0)

    scrollWindowTo(0)
    expect(restoration.positions.get('list').window).toBe(1800)

    addRows(restored, 100)
    await mutationsFlushed()
    expect(windowScroller.scrollTop).toBe(1800)
    expect(restored.scrollTop).toBe(0)
  })

  test('holds the target until rows that load after render arrive', async () => {
    leaveAndComeBack(renderShell())

    // Uncached Back: the tree is still a loading placeholder at render time.
    const restored = renderShell({ rows: 0 })
    dispatch('turbo:render')
    dispatch('turbo:load')
    expect(restored.scrollTop).toBe(0)
    expect(restoration.isRestoring()).toBe(true)

    // The clamped scroll of the loading content must not replace the target.
    restored.dispatchEvent(new Event('scroll'))
    expect(restoration.positions.get('list')).toEqual({ main: 2000, window: 0 })

    addRows(restored, 20)
    await mutationsFlushed()
    expect(restored.scrollTop).toBe(500)

    addRows(restored, 80)
    await mutationsFlushed()
    expect(restored.scrollTop).toBe(2000)

    // A content frame reload swaps the rows again; the target survives it.
    restored.replaceChildren()
    restored.scrollTop = 0
    await mutationsFlushed()
    addRows(restored, 100)
    await mutationsFlushed()
    expect(restored.scrollTop).toBe(2000)
  })

  test.each(['main', 'window'])('recovers from a late programmatic reset of %s scroll', async (surface) => {
    const initial = renderShell()
    const scroll = (main, top) => surface === 'main' ? scrollTo(main, top) : scrollWindowTo(top)
    scroll(initial, 2000)
    currentId = 'item'
    dispatch('turbo:visit', { action: 'advance' })
    currentId = 'list'
    dispatch('turbo:visit', { action: 'restore' })

    const restored = renderShell({ rows: 0 })
    dispatch('turbo:render')
    dispatch('turbo:load')
    addRows(restored, 100)
    await mutationsFlushed()

    const scroller = surface === 'main' ? restored : windowScroller
    expect(scroller.scrollTop).toBe(2000)

    // A tree reload can restore its own (clamped) view state after the last
    // DOM mutation. Only a scroll event signals this write.
    scroll(restored, 0)
    expect(scroller.scrollTop).toBe(2000)
    expect(restoration.positions.get('list')[surface]).toBe(2000)

    restored.dispatchEvent(new Event('wheel', { bubbles: true }))
    scroll(restored, 0)
    expect(scroller.scrollTop).toBe(0)
    expect(restoration.positions.get('list')[surface]).toBe(0)
  })

  test.each(['wheel', 'touchstart', 'pointerdown', 'keydown'])('stops holding once the user takes over with %s', async (type) => {
    leaveAndComeBack(renderShell())
    const restored = renderShell({ rows: 0 })
    dispatch('turbo:render')

    restored.dispatchEvent(new Event(type, { bubbles: true }))
    expect(restoration.isRestoring()).toBe(false)

    addRows(restored, 100)
    await mutationsFlushed()
    expect(restored.scrollTop).toBe(0)

    scrollTo(restored, 300)
    expect(restoration.positions.get('list').main).toBe(300)
  })

  test('stops holding when the timeout fires', async () => {
    leaveAndComeBack(renderShell())
    const restored = renderShell({ rows: 0 })
    dispatch('turbo:render')

    expect(timers).toHaveLength(1)
    expect(timers[0].delay).toBe(RESTORE_TIMEOUT_MS)
    timers[0].callback()
    expect(restoration.isRestoring()).toBe(false)

    addRows(restored, 100)
    await mutationsFlushed()
    expect(restored.scrollTop).toBe(0)
  })

  test('a new visit cancels a held restore', () => {
    leaveAndComeBack(renderShell())
    renderShell({ rows: 0 })
    dispatch('turbo:render')

    dispatch('turbo:visit', { action: 'advance' })
    expect(restoration.isRestoring()).toBe(false)
    expect(timers[0]).toBeNull()
  })

  test('keeps the list position when a frame advance swaps in shorter content', () => {
    const main = renderShell()
    scrollTo(main, 2000)

    // Turbo 8 pushes the frame's history entry before it swaps the content,
    // so the scroll caused by the swap belongs to the new entry.
    currentId = 'item'
    scrollTo(main, 0)
    dispatch('turbo:before-visit')
    dispatch('turbo:visit', { action: 'advance' })
    dispatch('turbo:render')
    dispatch('turbo:load')

    expect(restoration.positions.get('list')).toEqual({ main: 2000, window: 0 })
    expect(restoration.positions.get('item')).toEqual({ main: 0, window: 0 })
    expect(restoration.isRestoring()).toBe(false)
  })

  test('leaves the scroll alone for non-restore visits and unknown entries', () => {
    const main = renderShell()
    main.scrollTop = 50

    dispatch('turbo:visit', { action: 'advance' })
    dispatch('turbo:render')
    dispatch('turbo:load')
    currentId = 'never-saved'
    dispatch('turbo:visit', { action: 'restore' })
    dispatch('turbo:render')
    dispatch('turbo:load')

    expect(main.scrollTop).toBe(50)
    expect(restoration.isRestoring()).toBe(false)
  })

  test('ignores pages outside the workspace and scrolls on other elements', () => {
    document.body.innerHTML = '<main></main><div id="other"></div>'
    dispatch('turbo:before-visit')
    document.getElementById('other').dispatchEvent(new Event('scroll'))
    expect(restoration.positions.size).toBe(0)

    scrollTo(renderShell(), 700)
    dispatch('turbo:visit', { action: 'restore' })
    document.body.innerHTML = ''
    dispatch('turbo:render')
    dispatch('turbo:load')
    expect(restoration.positions.get('list').main).toBe(700)
  })

  test('does not save without a restoration identifier', () => {
    currentId = undefined
    scrollTo(renderShell(), 100)
    expect(restoration.positions.size).toBe(0)
  })

  test('stop removes every listener and releases a held restore', () => {
    leaveAndComeBack(renderShell())
    renderShell({ rows: 0 })
    dispatch('turbo:render')

    restoration.stop()
    expect(restoration.isRestoring()).toBe(false)
    scrollTo(renderShell(), 100)
    dispatch('turbo:before-visit')
    expect(restoration.positions.get('list')).toEqual({ main: 2000, window: 0 })
  })

  test('uses real timers by default', () => {
    jest.useFakeTimers()
    try {
      const timed = createWorkspaceScrollRestoration({ restorationId: () => 'timed' })
      timed.start()
      scrollTo(renderShell(), 400)
      dispatch('turbo:visit', { action: 'restore' })
      dispatch('turbo:render')
      expect(timed.isRestoring()).toBe(true)
      jest.advanceTimersByTime(RESTORE_TIMEOUT_MS)
      expect(timed.isRestoring()).toBe(false)

      dispatch('turbo:visit', { action: 'restore' })
      dispatch('turbo:render')
      timed.stop()
      expect(jest.getTimerCount()).toBe(0)
    } finally {
      jest.useRealTimers()
    }
  })

  test('startWorkspaceScrollRestoration wires the Turbo restoration identifier', () => {
    const win = { document, Turbo: { session: { restorationIdentifier: 'turbo-id' } } }
    const started = startWorkspaceScrollRestoration(win)
    try {
      scrollTo(renderShell(), 400)
      expect(started.positions.get('turbo-id').main).toBe(400)
    } finally {
      started.stop()
    }
  })

  test('startWorkspaceScrollRestoration tolerates a missing Turbo session', () => {
    const started = startWorkspaceScrollRestoration({ document })
    try {
      scrollTo(renderShell(), 400)
      expect(started.positions.size).toBe(0)
    } finally {
      started.stop()
    }
  })

  test('startWorkspaceScrollRestoration defaults to the global window', () => {
    const started = startWorkspaceScrollRestoration()
    started.stop()
    expect(started.positions.size).toBe(0)
  })
})
