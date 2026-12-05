/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'
import { announceFrameDelete, branchSpacer, removeDestroyedSubtrees, withoutDestroyed } from '../workspace_tree_removal'

describe('workspace_tree_removal', () => {
  const fakeController = () => {
    const treeTarget = document.createElement('nav')
    treeTarget.innerHTML = `
      <ul><li class="creative-workspace-tree-item" data-creative-id="1">
        <ul><li class="creative-workspace-tree-item" data-creative-id="2"></li></ul>
      </li></ul>`
    document.body.replaceChildren(treeTarget)
    return {
      treeTarget,
      nodesData: undefined,
      expandedCreativeIds: new Set(['1']),
      committedExpandedCreativeIds: new Set(['1']),
      pendingDropDestinationIds: new Set(),
      collapseEmptyBranch: jest.fn(),
      showStatus: jest.fn(),
      emptyTextValue: 'Empty',
    }
  }

  test('builds a hidden branch spacer', () => {
    const spacer = branchSpacer()
    expect(spacer.className).toBe('creative-workspace-tree-branch-spacer')
    expect(spacer.getAttribute('aria-hidden')).toBe('true')
  })

  test.each([
    ['no event', undefined],
    ['another event type', { type: 'workspace-tree:invalidate', detail: { removesSubtree: true } }],
    ['a delete without the flag', { type: 'creative-destroyed', detail: { creativeIds: ['2'] } }],
    ['a delete without detail', { type: 'creative-destroyed' }],
  ])('leaves %s to the refetch', (_label, event) => {
    expect(removeDestroyedSubtrees(fakeController(), event)).toBe(false)
  })

  test('prunes nested tree data, leaving leaves without a children list as they are', () => {
    const controller = fakeController()
    controller.nodesData = [{ id: 1, children: [{ id: 2 }, { id: 3 }] }]
    removeDestroyedSubtrees(controller, { type: 'creative-destroyed', detail: { creativeIds: ['2'], removesSubtree: true } })
    expect(controller.nodesData).toEqual([{ id: 1, children: [{ id: 3 }] }])
  })

  test('accepts a flagged delete without ids and before any tree data arrived', () => {
    const controller = fakeController()
    expect(removeDestroyedSubtrees(controller, { type: 'creative-destroyed', detail: { removesSubtree: true } })).toBe(true)
    expect(controller.treeTarget.querySelectorAll('.creative-workspace-tree-item')).toHaveLength(2)
  })

  test('removes a parent together with the child listed after it', () => {
    const controller = fakeController()
    removeDestroyedSubtrees(controller, { type: 'creative-destroyed', detail: { creativeIds: ['1', '2'], removesSubtree: true } })

    expect(controller.treeTarget.querySelector('.creative-workspace-tree-item')).toBeNull()
    expect(controller.nodesData).toEqual([])
    expect(controller.showStatus).toHaveBeenCalledWith('Empty')
    expect(controller.collapseEmptyBranch).not.toHaveBeenCalled()
  })

  test('forgets only the expansion of the listed creatives', () => {
    const controller = fakeController()
    // '2' is shown under link shell '1' but belongs to the surviving origin.
    controller.expandedCreativeIds.add('2')
    controller.pendingDropDestinationIds.add('1')
    removeDestroyedSubtrees(controller, { type: 'creative-destroyed', detail: { creativeIds: ['1'], removesSubtree: true } })
    expect([...controller.expandedCreativeIds]).toEqual(['2'])
    expect(controller.committedExpandedCreativeIds.size).toBe(0)
    expect(controller.pendingDropDestinationIds.size).toBe(0)
  })

  test('filters destroyed creatives out of a tree payload at any depth', () => {
    const tree = [{ id: 1, children: [{ id: 2 }, { id: 3, children: [{ id: 4 }] }] }, { id: 5 }]
    expect(withoutDestroyed({ destroyedCreativeIds: new Set(['4', '5']) }, tree))
      .toEqual([{ id: 1, children: [{ id: 2 }, { id: 3, children: [] }] }])
    expect(withoutDestroyed({ destroyedCreativeIds: new Set() }, tree)).toBe(tree)
    expect(withoutDestroyed({}, tree)).toBe(tree)
    expect(withoutDestroyed({ destroyedCreativeIds: new Set(['1']) }, undefined)).toEqual([])
  })

  test('asks for a refetch when the delete was too large to list', () => {
    const frame = document.createElement('turbo-frame')
    frame.innerHTML = '<template data-destroyed-creative-ids="refresh"></template>'
    const invalidate = jest.fn()
    const destroyed = jest.fn()
    document.addEventListener('workspace-tree:invalidate', invalidate)
    document.addEventListener('creative-destroyed', destroyed)
    announceFrameDelete({ target: frame })
    expect(invalidate).toHaveBeenCalledTimes(1)
    expect(destroyed).not.toHaveBeenCalled()
    expect(frame.querySelector('template')).toBeNull()
    document.removeEventListener('workspace-tree:invalidate', invalidate)
    document.removeEventListener('creative-destroyed', destroyed)
  })

  test('ignores a frame load without a target', () => {
    const listener = jest.fn()
    document.addEventListener('creative-destroyed', listener)
    announceFrameDelete({})
    expect(listener).not.toHaveBeenCalled()
    document.removeEventListener('creative-destroyed', listener)
  })
})
