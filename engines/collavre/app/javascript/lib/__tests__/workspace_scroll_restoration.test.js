/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'
import {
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
  let frames
  let restoration

  const renderShell = () => {
    document.body.innerHTML = '<div class="creative-workspace-shell"><main></main></div>'
    return workspaceScrollContainer()
  }
  const dispatch = (type, detail) => document.dispatchEvent(new CustomEvent(type, { detail }))
  const scrollTo = (main, top) => {
    main.scrollTop = top
    main.dispatchEvent(new Event('scroll'))
  }
  const flushFrames = () => frames.splice(0).forEach((callback) => callback())

  beforeEach(() => {
    currentId = 'list'
    frames = []
    restoration = createWorkspaceScrollRestoration({
      restorationId: () => currentId,
      requestFrame: (callback) => frames.push(callback)
    })
    restoration.start()
  })

  afterEach(() => {
    restoration.stop()
    document.body.innerHTML = ''
  })

  test('restores main scrollTop after a restore visit renders a fresh body', () => {
    scrollTo(renderShell(), 2000)

    dispatch('turbo:before-visit')
    currentId = 'item'
    dispatch('turbo:visit', { action: 'advance' })
    dispatch('turbo:load')

    currentId = 'list'
    dispatch('turbo:visit', { action: 'restore' })
    const restored = renderShell()
    dispatch('turbo:render')
    expect(restored.scrollTop).toBe(2000)

    restored.scrollTop = 0
    dispatch('turbo:load')
    expect(restored.scrollTop).toBe(2000)
    restored.scrollTop = 10
    flushFrames()
    expect(restored.scrollTop).toBe(2000)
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
    dispatch('turbo:load')

    expect(restoration.positions.get('list')).toBe(2000)
    expect(restoration.positions.get('item')).toBe(0)
    expect(frames).toHaveLength(0)
  })

  test('leaves the scroll alone for non-restore visits and unknown entries', () => {
    const main = renderShell()
    main.scrollTop = 50

    dispatch('turbo:visit', { action: 'advance' })
    dispatch('turbo:render')
    dispatch('turbo:load')
    currentId = 'never-saved'
    dispatch('turbo:visit', { action: 'restore' })
    dispatch('turbo:load')

    expect(main.scrollTop).toBe(50)
    expect(frames).toHaveLength(0)
  })

  test('ignores pages outside the workspace and scrolls on other elements', () => {
    document.body.innerHTML = '<main></main><div id="other"></div>'
    dispatch('turbo:before-visit')
    document.getElementById('other').dispatchEvent(new Event('scroll'))
    expect(restoration.positions.size).toBe(0)

    renderShell()
    scrollTo(workspaceScrollContainer(), 700)
    currentId = 'list'
    dispatch('turbo:visit', { action: 'restore' })
    document.body.innerHTML = ''
    dispatch('turbo:render')
    dispatch('turbo:load')
    flushFrames()
    expect(restoration.positions.get('list')).toBe(700)
  })

  test('does not save without a restoration identifier', () => {
    currentId = undefined
    scrollTo(renderShell(), 100)
    expect(restoration.positions.size).toBe(0)
  })

  test('stop removes every listener', () => {
    restoration.stop()
    scrollTo(renderShell(), 100)
    dispatch('turbo:before-visit')
    expect(restoration.positions.size).toBe(0)
  })

  test('startWorkspaceScrollRestoration wires Turbo and requestAnimationFrame', () => {
    const requestAnimationFrame = jest.fn()
    const win = { document, Turbo: { session: { restorationIdentifier: 'turbo-id' } }, requestAnimationFrame }
    const started = startWorkspaceScrollRestoration(win)
    try {
      scrollTo(renderShell(), 400)
      expect(started.positions.get('turbo-id')).toBe(400)

      dispatch('turbo:visit', { action: 'restore' })
      dispatch('turbo:load')
      expect(requestAnimationFrame).toHaveBeenCalledTimes(1)
    } finally {
      started.stop()
    }
  })

  test('startWorkspaceScrollRestoration tolerates a missing Turbo session', () => {
    const started = startWorkspaceScrollRestoration({ document, requestAnimationFrame: jest.fn() })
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
