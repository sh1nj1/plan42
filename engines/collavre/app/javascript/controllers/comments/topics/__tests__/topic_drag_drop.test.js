/** @jest-environment jsdom */
import { jest } from '@jest/globals'

const registry = {
    sources: [],
    zones: [],
    registerDragSource: jest.fn(source => registry.sources.push(source)),
    registerDropZone: jest.fn(zone => registry.zones.push(zone)),
}
const writeDragData = jest.fn()
const horizontalHit = jest.fn(() => 'left')

jest.unstable_mockModule('../../../../lib/dnd/registry', () => ({
    createDragDropRegistry: jest.fn(() => registry),
}))
jest.unstable_mockModule('../../../../lib/dnd/envelope', () => ({
    getDragKind: jest.fn(),
    readDragData: jest.fn(),
    writeDragData,
}))
jest.unstable_mockModule('../../../../lib/dnd/preview', () => ({
    previewDrop: jest.fn(),
    horizontalHit,
}))

const { createDragDropRegistry } = await import('../../../../lib/dnd/registry')
const {
    handleTopicDrop,
    registerTopicDragDrop,
    handleTopicDragStart,
    reorderTopics,
    handleTopicReorderDrop,
} = await import('../topic_drag_drop')

function controller(overrides = {}) {
    return {
        element: document.createElement('div'),
        creationContainerTarget: document.createElement('span'),
        creativeId: '42',
        _renderedCreativeId: '42',
        mainTopicId: '1',
        topics: [{ id: 1 }, { id: 2 }, { id: 3 }],
        canManageTopics: true,
        canCreateTopic: true,
        canSetPrimaryAgent: false,
        createTopicAndMoveComments: jest.fn().mockResolvedValue(),
        createTopicWithAgent: jest.fn().mockResolvedValue(),
        setTopicPrimaryAgent: jest.fn().mockResolvedValue(),
        dispatch: jest.fn(),
        renderTopics: jest.fn(),
        restoreSelection: jest.fn(),
        saveTopicOrder: jest.fn().mockResolvedValue(),
        handleTopicReorderDrop: jest.fn(),
        ...overrides,
    }
}

function chip(id) {
    const el = document.createElement('span')
    if (id !== undefined) el.dataset.id = id
    el.dataset.topicReorderable = 'true'
    el.innerHTML = '<span class="topic-drag-label">Topic</span>'
    return el
}

beforeEach(() => {
    registry.sources.length = 0
    registry.zones.length = 0
    jest.clearAllMocks()
    global.requestAnimationFrame = fn => { fn(); return 1 }
})

describe('handleTopicDrop', () => {
    test('comments dropped on the creation container become a new topic', async () => {
        const c = controller()
        await handleTopicDrop(c, 'comments', { el: c.creationContainerTarget, ids: [5, 6], payload: {} })
        expect(c.createTopicAndMoveComments).toHaveBeenCalledWith([5, 6])
    })

    test('an agent dropped on the creation container gets its own topic', async () => {
        const c = controller()
        await handleTopicDrop(c, 'agent', { el: c.creationContainerTarget, ids: [7], payload: { name: 'Bot' } })
        expect(c.createTopicWithAgent).toHaveBeenCalledWith({ name: 'Bot', id: 7 })
    })

    test('an agent dropped on a chip (or All Messages → Main) becomes its primary agent', async () => {
        const c = controller()
        await handleTopicDrop(c, 'agent', { el: chip('3'), ids: [7], payload: {} })
        await handleTopicDrop(c, 'agent', { el: chip(''), ids: [8], payload: {} })
        expect(c.setTopicPrimaryAgent).toHaveBeenNthCalledWith(1, '3', { id: 7 })
        expect(c.setTopicPrimaryAgent).toHaveBeenNthCalledWith(2, '1', { id: 8 })
    })

    test('an agent dropped on All Messages without Main does nothing', async () => {
        const c = controller({ mainTopicId: null })
        await handleTopicDrop(c, 'agent', { el: chip(''), ids: [7], payload: {} })
        expect(c.setTopicPrimaryAgent).not.toHaveBeenCalled()
    })

    test('comments dropped on a chip are moved by the list controller', async () => {
        const c = controller()
        await handleTopicDrop(c, 'comments', { el: chip('2'), ids: [5], payload: {} })
        expect(c.dispatch).toHaveBeenCalledWith('move-to-topic', { detail: { commentIds: [5], targetTopicId: '2' } })
    })
})

describe('registerTopicDragDrop', () => {
    test('registers the chip source and the comment, agent and reorder zones', async () => {
        const c = controller()
        const dnd = registerTopicDragDrop(c)
        expect(dnd).toBe(registry)
        expect(createDragDropRegistry).toHaveBeenCalledWith(expect.objectContaining({ root: c.element }))
        expect(registry.zones.map(zone => zone.accepts)).toEqual([['comments'], ['agent'], ['topic']])
        expect(registry.zones.map(zone => zone.dropEffect)).toEqual(['move', 'copy', undefined])

        const [source] = registry.sources
        const el = chip('2')
        const event = { preventDefault: jest.fn(), dataTransfer: {} }
        source.onDragStart({ event, el })
        expect(c.draggingTopicId).toBe('2')
        el.classList.add('topic-dragging')
        source.onDragEnd({ el })
        expect(c.draggingTopicId).toBeNull()
        expect(el.classList.contains('topic-dragging')).toBe(false)

        await registry.zones[0].onDrop({ el: c.creationContainerTarget, ids: [9], payload: {} })
        expect(c.createTopicAndMoveComments).toHaveBeenCalledWith([9])

        const reorder = registry.zones[2]
        reorder.onDrop({ el: chip('1'), ids: ['2'], hit: 'left' })
        expect(c.handleTopicReorderDrop).toHaveBeenCalledWith({ el: expect.any(HTMLElement), ids: ['2'], hit: 'left' })

        expect(reorder.hitTest({ el: chip('1'), event: {} })).toBeNull()
        c.draggingTopicId = '2'
        expect(reorder.hitTest({ el: chip('2'), event: {} })).toBeNull()
        expect(reorder.hitTest({ el: chip('1'), event: {} })).toBe('left')
    })
})

describe('handleTopicDragStart', () => {
    test('refuses a chip without an id', () => {
        const c = controller()
        const event = { preventDefault: jest.fn(), dataTransfer: {} }
        expect(handleTopicDragStart(c, { event, el: chip() })).toBe(false)
        expect(writeDragData).not.toHaveBeenCalled()
    })

    test('copies a chip while another creative is active', () => {
        const c = controller({ creativeId: '43' })
        const event = { dataTransfer: {} }
        handleTopicDragStart(c, { event, el: chip('2') })
        expect(writeDragData).toHaveBeenCalledWith(event.dataTransfer, { kind: 'topic', ids: ['2'], payload: { sourceCreativeId: '42', topicName: 'Topic' } })
        expect(c.draggingTopicId).toBeNull()
        expect(event.dataTransfer.effectAllowed).toBe('copy')
    })

    test('writes the topic envelope and marks the chip once still dragging', () => {
        const queued = []
        global.requestAnimationFrame = fn => { queued.push(fn); return 1 }
        const c = controller()
        const event = { preventDefault: jest.fn(), dataTransfer: {} }
        const el = chip('2')
        handleTopicDragStart(c, { event, el })
        expect(writeDragData).toHaveBeenCalledWith(event.dataTransfer, { kind: 'topic', ids: ['2'], payload: { sourceCreativeId: '42', topicName: 'Topic' } })
        expect(event.dataTransfer.effectAllowed).toBe('copyMove')

        c.draggingTopicId = null
        queued[0]()
        expect(el.classList.contains('topic-dragging')).toBe(false)
        c.draggingTopicId = '2'
        queued[0]()
        expect(el.classList.contains('topic-dragging')).toBe(true)
    })
})

describe('reorderTopics', () => {
    const topics = [{ id: 1 }, { id: 2 }, { id: 3 }, { id: 4 }]
    const ids = list => list.map(t => t.id)

    test('moves forward before or after the target', () => {
        expect(ids(reorderTopics(topics, 1, 3, true))).toEqual([2, 1, 3, 4])
        expect(ids(reorderTopics(topics, 1, 3, false))).toEqual([2, 3, 1, 4])
    })

    test('moves backward before or after the target', () => {
        expect(ids(reorderTopics(topics, 4, 2, true))).toEqual([1, 4, 2, 3])
        expect(ids(reorderTopics(topics, 4, 2, false))).toEqual([1, 2, 4, 3])
    })

    test('returns null for an unknown topic and never mutates the input', () => {
        expect(reorderTopics(topics, 9, 2, true)).toBeNull()
        expect(reorderTopics(topics, 1, 9, true)).toBeNull()
        expect(ids(topics)).toEqual([1, 2, 3, 4])
    })
})

describe('handleTopicReorderDrop', () => {
    test('ignores drops without both ids or onto the dragged chip', async () => {
        const c = controller()
        await handleTopicReorderDrop(c, { el: chip('2'), ids: [], hit: 'left' })
        await handleTopicReorderDrop(c, { el: chip(), ids: ['1'], hit: 'left' })
        await handleTopicReorderDrop(c, { el: chip('1'), ids: ['1'], hit: 'left' })
        await handleTopicReorderDrop(c, { el: chip('9'), ids: ['1'], hit: 'left' })
        expect(c.renderTopics).not.toHaveBeenCalled()
        expect(c.saveTopicOrder).not.toHaveBeenCalled()
    })

    test('re-renders the new order and saves it', async () => {
        const c = controller()
        await handleTopicReorderDrop(c, { el: chip('1'), ids: ['3'], hit: 'right' })
        expect(c.topics.map(t => t.id)).toEqual([1, 3, 2])
        expect(c.renderTopics).toHaveBeenCalledWith(c.topics, true, true, false)
        expect(c.restoreSelection).toHaveBeenCalled()
        expect(c.saveTopicOrder).toHaveBeenCalledWith([1, 3, 2])
    })
})
